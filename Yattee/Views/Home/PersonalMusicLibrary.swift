import Foundation

struct PersonalMusicTrack: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let title: String
    let artist: String
    let album: String
    let seconds: Int
    let videoID: String?

    func sameRecording(title otherTitle: String?, artist otherArtist: String?, album otherAlbum: String?, seconds duration: TimeInterval) -> Bool {
        func same(_ a: String, _ b: String?) -> Bool {
            a.trimmingCharacters(in: .whitespacesAndNewlines).localizedCaseInsensitiveCompare(
                (b ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
        }
        return same(title, otherTitle) && same(artist, otherArtist) && same(album, otherAlbum) &&
            abs(duration - TimeInterval(seconds)) < 3
    }

    var video: Video? {
        guard let videoID else { return nil }
        return video(withID: videoID)
    }

    func video(withID videoID: String) -> Video {
        Video(id: .global(videoID), title: title, description: nil,
                     author: Author(id: "", name: artist, hasRealChannelInfo: false),
                     duration: TimeInterval(seconds), publishedAt: nil, publishedText: nil,
                     viewCount: nil, likeCount: nil, thumbnails: [], isLive: false,
                     isUpcoming: false, scheduledStartTime: nil)
    }
}

enum PersonalMusicLibrary {
    static let tracks: [PersonalMusicTrack] = {
        let bundled = Bundle.main.url(forResource: "PersonalMusicLibrary", withExtension: "json")
        let saved = URL.applicationSupportDirectory.appending(path: "PersonalMusic/catalog.json")
        return load(bundled: bundled, saved: saved)
    }()

    static func visibleTracks(_ tracks: [PersonalMusicTrack], query: String, matches: [String: PersonalMusicVersions]?) -> [PersonalMusicTrack] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return tracks.filter { track in
            if let matches, matches[track.id] == nil { return false }
            return term.isEmpty || [track.title, track.artist, track.album].contains { $0.localizedStandardContains(term) }
        }
    }

    static func queue(startingAt track: PersonalMusicTrack, rows: [PersonalMusicTrack], matches: [String: PersonalMusicVersions]?) -> [Video] {
        guard let start = rows.firstIndex(of: track) else { return [] }
        return rows[start...].compactMap { row in
            if let matches { return matches[row.id].map { row.video(withID: $0.musicVideoID) } }
            return row.video
        }
    }

    static func load(bundled: URL?, saved: URL) -> [PersonalMusicTrack] {
        for source in [bundled, saved].compactMap({ $0 }) {
            guard let data = try? Data(contentsOf: source), data.count < 10_000_000,
                  let tracks = try? JSONDecoder().decode([PersonalMusicTrack].self, from: data),
                  !tracks.isEmpty, Set(tracks.map(\.id)).count == tracks.count,
                  tracks.allSatisfy({ !$0.title.isEmpty && !$0.id.isEmpty && $0.seconds >= 0 &&
                      ($0.videoID == nil || $0.videoID?.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil) })
            else { continue }
            if source == bundled, (try? Data(contentsOf: saved)) != data {
                try? FileManager.default.createDirectory(at: saved.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: saved, options: .atomic)
            }
            return tracks
        }
        return []
    }
}

#if os(iOS)
import SwiftUI

struct PersonalMusicLibraryLink: View {
    var body: some View {
        if !PersonalMusicLibrary.tracks.isEmpty {
            NavigationLink {
                PersonalMusicLibraryView()
            } label: {
                Label("music.personal.title", systemImage: "music.note.list")
            }
        }
    }
}

private struct PersonalMusicLibraryView: View {
    @Environment(\.appEnvironment) private var app
    @State private var query = ""

    @State private var onlyMusicVideos = false
    @State private var filter = PersonalMusicVideoFilter()
    @State private var retryCount = 0

    var body: some View {
        let tracks = PersonalMusicLibrary.tracks
        let matches = onlyMusicVideos ? filter.matches : nil
        let rows = PersonalMusicLibrary.visibleTracks(tracks, query: query, matches: matches)
        List {
            Toggle(isOn: $onlyMusicVideos) {
                Label("music.personal.onlyMV", systemImage: "music.note.tv")
            }
            .accessibilityIdentifier("music.personal.onlyMV")
            if onlyMusicVideos {
                if filter.isChecking {
                    ProgressView(value: Double(filter.checked), total: Double(max(1, tracks.count))) {
                        Text("music.personal.checkMV \(filter.checked) \(tracks.count)")
                    }
                } else if filter.interrupted {
                    HStack {
                        Text("music.personal.mvInterrupted")
                        Spacer()
                        Button(String(localized: "common.retry")) { retryCount += 1 }
                    }
                } else if rows.isEmpty {
                    Text("music.personal.noMV").foregroundStyle(.secondary)
                }
            }
            ForEach(rows) { track in
                if onlyMusicVideos || track.videoID != nil {
                    Button {
                        guard let app else { return }
                        let videos = PersonalMusicLibrary.queue(startingAt: track, rows: rows, matches: matches)
                        RecommendationQueue(videos: videos, sourceLabel: String(localized: "music.personal.title"),
                                            queueSource: onlyMusicVideos ? .officialMusicVideos : nil).start(in: app)
                    } label: {
                        row(track)
                    }
                    .buttonStyle(.plain)
                } else {
                    NavigationLink {
                        PersonalMusicOriginalView(track: track)
                    } label: {
                        row(track)
                    }
                }
            }
        }
        .navigationTitle(Text("music.personal.title"))
        .searchable(text: $query)
        .task(id: onlyMusicVideos ? retryCount : nil) {
            if onlyMusicVideos { await filter.scan(tracks, retry: retryCount > 0) }
        }
    }

    private func row(_ track: PersonalMusicTrack) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: track.title)
            Text(verbatim: [track.artist, track.album].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.subheadline).foregroundStyle(.secondary)
            if !onlyMusicVideos, track.videoID == nil {
                Label("music.personal.original", systemImage: "music.note").font(.caption)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}
#endif
