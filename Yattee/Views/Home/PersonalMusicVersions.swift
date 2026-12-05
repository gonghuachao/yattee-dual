//
//  PersonalMusicVersions.swift
//  Yattee
//
//  Resolve the selected library recording using YouTube Music's typed song and video results.
//

import Foundation
import Observation

struct PersonalMusicVersions: Codable, Hashable, Sendable {
    let track: PersonalMusicTrack
    /// A nil ID means the original is a recording in the device's Apple Music library.
    let originalID: String?
    let musicVideoID: String

    func includes(_ id: String) -> Bool { originalID == id || musicVideoID == id }
}

struct PersonalMusicCandidate: Hashable, Sendable {
    enum Kind: String, Sendable { case song = "MUSIC_VIDEO_TYPE_ATV", video = "MUSIC_VIDEO_TYPE_OMV" }
    let id: String
    let kind: Kind
    let title: String
    let artistNames: [String]
    let artistIDs: [String]
    let seconds: Int?

    private static func normalized(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    }

    private func matches(_ track: PersonalMusicTrack) -> Bool {
        let titleKey = Self.normalized(track.title)
        let artistKey = Self.normalized(track.artist)
        let credits = [", ", " & ", "、", " / ", "; "].map { Self.normalized(artistNames.joined(separator: $0)) }
        guard !titleKey.isEmpty, !artistKey.isEmpty, titleKey == Self.normalized(title),
              credits.contains(artistKey), !artistIDs.isEmpty else { return false }
        // An unqualified song title on a live, acoustic or remix album doesn't identify the studio take.
        let edition = #"\b(live|remix|acoustic|instrumental|karaoke|demo)\b|现场|現場|演唱会|演唱會|伴奏"#
        if Self.normalized(track.album).range(of: edition, options: .regularExpression) != nil,
           titleKey.range(of: edition, options: .regularExpression) == nil { return false }
        return true
    }

    static func pair(for track: PersonalMusicTrack, songs: [Self], videos: [Self]) -> PersonalMusicVersions? {
        let audio = songs.filter { $0.kind == .song && $0.matches(track) }
        let official = videos.filter { $0.kind == .video && $0.matches(track) }
        func unique(_ candidates: [Self]) -> Self? {
            Set(candidates.map(\.id)).count == 1 ? candidates.first : nil
        }
        if let mapped = track.videoID {
            if let original = audio.first(where: { $0.id == mapped }),
               let mv = unique(official.filter { $0.artistIDs == original.artistIDs && $0.id != mapped }) {
                return .init(track: track, originalID: mapped, musicVideoID: mv.id)
            }
            if let mv = official.first(where: { $0.id == mapped }),
               let original = unique(audio.filter { $0.artistIDs == mv.artistIDs && $0.id != mapped &&
                   $0.seconds.map { abs($0 - track.seconds) <= 5 } == true }) {
                return .init(track: track, originalID: original.id, musicVideoID: mapped)
            }
            return nil
        }
        guard let mv = unique(official) else { return nil }
        return .init(track: track, originalID: nil, musicVideoID: mv.id)
    }

    static func parse(_ data: Data) throws -> [Self] {
        typealias Object = [String: Any]
        func nested(_ object: Object, _ keys: String...) -> Object {
            keys.reduce(object) { $0[$1] as? Object ?? [:] }
        }
        let root = try JSONSerialization.jsonObject(with: data) as? Object ?? [:]
        guard let tabs = nested(root, "contents", "tabbedSearchResultsRenderer")["tabs"] as? [Object] else {
            throw URLError(.cannotParseResponse)
        }
        var candidates: [Self] = []
        var receivedResults = false
        for tab in tabs {
            let sections = nested(tab, "tabRenderer", "content", "sectionListRenderer")["contents"] as? [Object] ?? []
            for section in sections {
                if let messages = nested(section, "itemSectionRenderer")["contents"] as? [Object],
                   messages.contains(where: { $0["messageRenderer"] != nil }) {
                    receivedResults = true
                }
                guard let rows = nested(section, "musicShelfRenderer")["contents"] as? [Object] else { continue }
                receivedResults = true
                for row in rows {
                    guard let columns = nested(row, "musicResponsiveListItemRenderer")["flexColumns"] as? [Object],
                          columns.count >= 2 else { continue }
                    let titleRuns = nested(columns[0], "musicResponsiveListItemFlexColumnRenderer", "text")["runs"] as? [Object] ?? []
                    guard titleRuns.count == 1, let run = titleRuns.first, let title = run["text"] as? String else { continue }
                    let endpoint = nested(run, "navigationEndpoint", "watchEndpoint")
                    guard let id = endpoint["videoId"] as? String,
                          id.range(of: "^[a-zA-Z0-9_-]{11}$", options: .regularExpression) != nil,
                          let type = nested(endpoint, "watchEndpointMusicSupportedConfigs", "watchEndpointMusicConfig")["musicVideoType"] as? String,
                          let kind = Kind(rawValue: type) else { continue }
                    let runs = nested(columns[1], "musicResponsiveListItemFlexColumnRenderer", "text")["runs"] as? [Object] ?? []
                    var names: [String] = []
                    var ids: [String] = []
                    for credit in runs {
                        let browse = nested(credit, "navigationEndpoint", "browseEndpoint")
                        guard nested(browse, "browseEndpointContextSupportedConfigs", "browseEndpointContextMusicConfig")["pageType"] as? String == "MUSIC_PAGE_TYPE_ARTIST",
                              let channel = browse["browseId"] as? String, channel.hasPrefix("UC"),
                              let name = credit["text"] as? String, !name.isEmpty else { continue }
                        names.append(name)
                        ids.append(channel)
                    }
                    guard !ids.isEmpty else { continue }
                    let duration = runs.compactMap { $0["text"] as? String }.last.flatMap { value -> Int? in
                        guard value.range(of: #"^\d{1,3}:\d{2}(:\d{2})?$"#, options: .regularExpression) != nil else { return nil }
                        return value.split(separator: ":").compactMap { Int($0) }.reduce(0) { $0 * 60 + $1 }
                    }
                    candidates.append(.init(id: id, kind: kind, title: title, artistNames: names, artistIDs: ids, seconds: duration))
                }
            }
        }
        guard receivedResults else { throw URLError(.cannotParseResponse) }
        return candidates
    }
}

actor PersonalMusicVersionResolver {
    static let shared = PersonalMusicVersionResolver()
    typealias Lookup = @Sendable (PersonalMusicTrack, PersonalMusicCandidate.Kind) async throws -> [PersonalMusicCandidate]
    enum Result: Sendable {
        case match(PersonalMusicVersions)
        case noMatch
        case unavailable

        var versions: PersonalMusicVersions? {
            if case .match(let versions) = self { return versions }
            return nil
        }
    }

    private struct Entry: Codable {
        // Positive entries keep the format written by previous app versions.
        let versions: PersonalMusicVersions?
        let unmatchedTrack: PersonalMusicTrack?
        let found: Date

        func result(for track: PersonalMusicTrack, now: Date) -> Result? {
            let age = now.timeIntervalSince(found)
            if let versions, versions.track == track, age < 30 * 86400 { return .match(versions) }
            if unmatchedTrack == track, age < 86400 { return .noMatch }
            return nil
        }
    }

    private let cacheURL: URL
    private let lookup: Lookup
    private var entries: [String: Entry]
    private var retryAfter: [PersonalMusicTrack: Date] = [:]
    private var pending: [PersonalMusicTrack: Task<Result, Never>] = [:]
    private var unsaved = 0

    init(cacheURL: URL = URL.applicationSupportDirectory.appending(path: "PersonalMusic/versions-v1.json"),
         lookup: @escaping Lookup = { try await PersonalMusicVersionResolver.search($0, $1) }) {
        self.cacheURL = cacheURL
        self.lookup = lookup
        entries = (try? JSONDecoder().decode([String: Entry].self, from: Data(contentsOf: cacheURL))) ?? [:]
        entries = entries.filter { Date().timeIntervalSince($0.value.found) < 30 * 86400 }
    }

    func cachedResults(for tracks: [PersonalMusicTrack]) -> (matches: [String: PersonalMusicVersions], remaining: [PersonalMusicTrack]) {
        let now = Date()
        var matches: [String: PersonalMusicVersions] = [:]
        var remaining: [PersonalMusicTrack] = []
        for track in tracks {
            switch entries[track.id]?.result(for: track, now: now) {
            case .match(let versions): matches[track.id] = versions
            case .noMatch: break
            default: remaining.append(track)
            }
        }
        return (matches, remaining)
    }

    func versions(forVideo id: String, tracks: [PersonalMusicTrack]) async -> PersonalMusicVersions? {
        let matches = tracks.filter { track in
            if track.videoID == id { return true }
            guard let saved = entries[track.id]?.versions, saved.track == track else { return false }
            return saved.includes(id)
        }
        guard matches.count == 1, let track = matches.first else { return nil }
        return await versions(for: track)
    }

    func versions(for track: PersonalMusicTrack) async -> PersonalMusicVersions? {
        let result = await result(for: track)
        save()
        return result.versions
    }

    func result(for track: PersonalMusicTrack, retry: Bool = false) async -> Result {
        if let cached = entries[track.id]?.result(for: track, now: Date()) { return cached }
        if let task = pending[track] { return await task.value }
        if !retry, retryAfter[track].map({ $0 > Date() }) == true { return .unavailable }
        let task = Task { await resolve(track) }
        pending[track] = task
        return await task.value
    }

    private func resolve(_ track: PersonalMusicTrack) async -> Result {
        defer { pending[track] = nil }
        do {
            let videos = try await lookup(track, .video)
            let songs = track.videoID == nil || videos.isEmpty ? [] : try await lookup(track, .song)
            let versions = PersonalMusicCandidate.pair(for: track, songs: songs, videos: videos)
            entries[track.id] = Entry(versions: versions, unmatchedTrack: versions == nil ? track : nil, found: Date())
            retryAfter[track] = nil
            unsaved += 1
            if unsaved >= 12 { save() }
            return versions.map(Result.match) ?? .noMatch
        } catch {
            retryAfter[track] = Date().addingTimeInterval(30)
            return .unavailable
        }
    }

    func save() {
        guard unsaved > 0 else { return }
        do {
            try FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(entries).write(to: cacheURL, options: .atomic)
            unsaved = 0
        } catch {
            // In-memory results remain available. A later save retries the write.
        }
    }

    static func search(_ track: PersonalMusicTrack, _ kind: PersonalMusicCandidate.Kind) async throws -> [PersonalMusicCandidate] {
        let url = URL(string: "https://music.youtube.com/youtubei/v1/search?prettyPrint=false")!
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "context": ["client": ["clientName": "WEB_REMIX", "clientVersion": "1.20250101.01.00", "hl": "en"]],
            "query": "\(track.artist) \(track.title)",
            "params": kind == .song ? "EgWKAQIIAWoKEAkQBRAKEAMQBA%3D%3D" : "EgWKAQIQAWoKEAkQBRAKEAMQBA%3D%3D"
        ])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, data.count < 8_000_000 else {
            throw URLError(.badServerResponse)
        }
        return try PersonalMusicCandidate.parse(data)
    }
}

/// Publishes the cache before scheduling any searches. Leaving the filter stops further scheduling.
@MainActor @Observable final class PersonalMusicVideoFilter {
    private(set) var matches: [String: PersonalMusicVersions] = [:]
    private(set) var checked = 0
    private(set) var isChecking = false
    private(set) var interrupted = false

    func scan(_ tracks: [PersonalMusicTrack], using resolver: PersonalMusicVersionResolver = .shared, retry: Bool = false) async {
        isChecking = true
        interrupted = false
        let cached = await resolver.cachedResults(for: tracks)
        guard !Task.isCancelled else { return }
        matches = cached.matches
        checked = tracks.count - cached.remaining.count
        var remaining = cached.remaining.makeIterator()

        await withTaskGroup(of: PersonalMusicVersionResolver.Result.self) { group in
            @MainActor func scheduleNext() {
                guard !Task.isCancelled, !interrupted, let track = remaining.next() else { return }
                _ = group.addTaskUnlessCancelled { await resolver.result(for: track, retry: retry) }
            }
            for _ in 0..<3 { scheduleNext() }
            while let result = await group.next() {
                guard !Task.isCancelled else { break }
                switch result {
                case .match(let versions):
                    matches[versions.track.id] = versions
                    checked += 1
                case .noMatch:
                    checked += 1
                case .unavailable:
                    interrupted = true
                }
                scheduleNext()
            }
        }
        if !Task.isCancelled { isChecking = false }
        await resolver.save()
    }
}
