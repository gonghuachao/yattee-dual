//
//  PersonalMusicVersionsTests.swift
//  YatteeTests
//
//  Ensure alternates belong to the same recording and survive a relaunch.
//

import Foundation
import Testing
@testable import Yattee

struct PersonalMusicVersionsTests {
    private let track = PersonalMusicTrack(id: "fixture", title: "Someone Like You", artist: "Adele", album: "21", seconds: 285, videoID: "UQ8cXH7qbVU")

    private func row(_ id: String, _ type: String, title: String = "Someone Like You", artist: String = "Adele",
                     channel: String = "UCArtist", page: String = "MUSIC_PAGE_TYPE_ARTIST") -> [String: Any] {
        let watch: [String: Any] = ["videoId": id, "watchEndpointMusicSupportedConfigs": ["watchEndpointMusicConfig": ["musicVideoType": type]]]
        let browse: [String: Any] = ["browseId": channel, "browseEndpointContextSupportedConfigs": ["browseEndpointContextMusicConfig": ["pageType": page]]]
        let titleRuns: [[String: Any]] = [["text": title, "navigationEndpoint": ["watchEndpoint": watch]]]
        let credits: [[String: Any]] = [["text": artist, "navigationEndpoint": ["browseEndpoint": browse]], ["text": " • "], ["text": "4:46"]]
        let columns = [titleRuns, credits].map { ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": $0]]] }
        return ["musicResponsiveListItemRenderer": ["flexColumns": columns]]
    }

    private func parse(_ rows: [[String: Any]]) throws -> [PersonalMusicCandidate] {
        let sections = [["musicShelfRenderer": ["contents": rows]]]
        let tabs = [["tabRenderer": ["content": ["sectionListRenderer": ["contents": sections]]]]]
        let data = try JSONSerialization.data(withJSONObject: ["contents": ["tabbedSearchResultsRenderer": ["tabs": tabs]]])
        return try PersonalMusicCandidate.parse(data)
    }

    @Test func onlyOfficialVideoFromSameArtistPairsWithTheCatalogRecording() throws {
        let audio = try parse([row("UQ8cXH7qbVU", "MUSIC_VIDEO_TYPE_ATV")])
        let invalid = try parse([
            row("abc123def40", "MUSIC_VIDEO_TYPE_UGC"),
            row("abc123def41", "MUSIC_VIDEO_TYPE_OMV", title: "Someone Like You (Live)"),
            row("abc123def42", "MUSIC_VIDEO_TYPE_OMV", artist: "Cover Artist"),
            row("abc123def43", "MUSIC_VIDEO_TYPE_OMV", channel: "UCNamesake"),
            row("abc123def44", "MUSIC_VIDEO_TYPE_OMV", page: "MUSIC_PAGE_TYPE_USER_CHANNEL"),
            row("bad-id", "MUSIC_VIDEO_TYPE_OMV")
        ])
        #expect(PersonalMusicCandidate.pair(for: track, songs: audio, videos: invalid) == nil)
        let valid = try parse([row("hLQl3WQQoQ0", "MUSIC_VIDEO_TYPE_OMV")])
        let pair = PersonalMusicCandidate.pair(for: track, songs: audio, videos: invalid + valid)
        #expect(pair?.originalID == track.videoID)
        #expect(pair?.musicVideoID == "hLQl3WQQoQ0")
        #expect(PersonalMusicCandidate.pair(for: track, songs: [], videos: valid) == nil)
        let ambiguous = try parse([row("abc123def45", "MUSIC_VIDEO_TYPE_OMV")])
        #expect(PersonalMusicCandidate.pair(for: track, songs: audio, videos: valid + ambiguous) == nil)
    }

    @Test func anUnrecognizedResponseIsRetryableAndAnEmptyResultShelfIsAMiss() throws {
        let malformed = Data(#"{"contents":{"tabbedSearchResultsRenderer":{"tabs":[{}]}}}"#.utf8)
        #expect(throws: URLError.self) { try PersonalMusicCandidate.parse(malformed) }
        #expect(try parse([]).isEmpty)
    }

    @Test func localOriginalAndMappedMVKeepTheirOriginalSource() throws {
        let local = PersonalMusicTrack(id: "local", title: track.title, artist: track.artist, album: track.album, seconds: 285, videoID: nil)
        let alreadyMV = PersonalMusicTrack(id: "mv", title: track.title, artist: track.artist, album: track.album, seconds: 285, videoID: "hLQl3WQQoQ0")
        let songs = try parse([row("UQ8cXH7qbVU", "MUSIC_VIDEO_TYPE_ATV")])
        let videos = try parse([row("hLQl3WQQoQ0", "MUSIC_VIDEO_TYPE_OMV")])
        #expect(PersonalMusicCandidate.pair(for: local, songs: songs, videos: videos) == .init(track: local, originalID: nil, musicVideoID: "hLQl3WQQoQ0"))
        #expect(PersonalMusicCandidate.pair(for: alreadyMV, songs: songs, videos: videos)?.originalID == "UQ8cXH7qbVU")
        let live = PersonalMusicTrack(id: "live", title: track.title, artist: track.artist, album: "Live at Home", seconds: 285, videoID: nil)
        #expect(PersonalMusicCandidate.pair(for: live, songs: songs, videos: videos) == nil)
    }

    @Test func verifiedPairsPersistAndReverseWithoutAnotherSearch() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "pairs.json")
        let songs = try parse([row("UQ8cXH7qbVU", "MUSIC_VIDEO_TYPE_ATV")])
        let videos = try parse([row("hLQl3WQQoQ0", "MUSIC_VIDEO_TYPE_OMV")])
        let service = PersonalMusicVersionResolver(cacheURL: url) { _, kind in kind == .song ? songs : videos }
        let found = await service.versions(forVideo: "UQ8cXH7qbVU", tracks: [track])
        #expect(found?.musicVideoID == "hLQl3WQQoQ0")
        let offline = PersonalMusicVersionResolver(cacheURL: url) { _, _ in throw URLError(.notConnectedToInternet) }
        #expect(await offline.versions(forVideo: "hLQl3WQQoQ0", tracks: [track]) == found)
        let changed = PersonalMusicTrack(id: track.id, title: "Other", artist: track.artist, album: track.album, seconds: track.seconds, videoID: track.videoID)
        #expect(await offline.versions(forVideo: "hLQl3WQQoQ0", tracks: [changed]) == nil)
    }
}

@MainActor
extension PersonalMusicVersionsTests {
    private func track(_ number: Int, mapped: Bool = false) -> PersonalMusicTrack {
        .init(id: String(number), title: "Song \(number)", artist: number.isMultiple(of: 2) ? "Selected" : "Other",
              album: "Album", seconds: 100, videoID: mapped ? String(format: "a%010d", number) : nil)
    }

    private actor Fixture {
        var visits: [String] = []
        var active = 0
        var peak = 0
        var unavailable: Bool

        init(unavailable: Bool = false) { self.unavailable = unavailable }
        func goOnline() { unavailable = false }
        func search(_ track: PersonalMusicTrack, _ kind: PersonalMusicCandidate.Kind) async throws -> [PersonalMusicCandidate] {
            visits.append(track.id)
            active += 1
            peak = max(peak, active)
            defer { active -= 1 }
            try await Task.sleep(for: .milliseconds(5))
            if unavailable { throw URLError(.notConnectedToInternet) }
            guard track.id != "2" else { return [] }
            let id = kind == .song ? track.videoID! : String(format: "v%010d", Int(track.id)!)
            return [.init(id: id, kind: kind, title: track.title, artistNames: [track.artist],
                          artistIDs: ["UCArtist"], seconds: track.seconds)]
        }
    }

    @Test func cachedRowsAppearBeforeLookupAndScansComposeWithSearchAndQueueOrder() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "pairs.json")
        let tracks = (0..<10).map { track($0, mapped: $0 == 4) }
        let seed = Fixture()
        let warm = PersonalMusicVersionResolver(cacheURL: url) { try await seed.search($0, $1) }
        _ = await warm.versions(for: tracks[8])
        _ = await warm.versions(for: tracks[2])

        let filter = PersonalMusicVideoFilter()
        let fixture = Fixture()
        let resolver = PersonalMusicVersionResolver(cacheURL: url) { track, kind in
            #expect(await filter.matches["8"] != nil)
            #expect(await filter.checked >= 2)
            return try await fixture.search(track, kind)
        }
        await filter.scan(tracks, using: resolver)
        #expect(await fixture.peak == 3)
        let visits = await fixture.visits
        #expect(!visits.contains("8") && !visits.contains("2"))
        #expect(filter.checked == tracks.count && !filter.interrupted)
        let rows = PersonalMusicLibrary.visibleTracks(tracks, query: " selected ", matches: filter.matches)
        #expect(rows.map(\.id) == ["0", "4", "6", "8"])
        let queue = PersonalMusicLibrary.queue(startingAt: tracks[4], rows: rows, matches: filter.matches)
        #expect(queue.map(\.id.videoID) == ["v0000000004", "v0000000006", "v0000000008"])
        #expect(PersonalMusicLibrary.visibleTracks(tracks, query: "Song 2", matches: nil) == [tracks[2]])
        #expect(PersonalMusicLibrary.queue(startingAt: tracks[0], rows: tracks, matches: nil).map(\.id.videoID) == [tracks[4].videoID!])
    }

    @Test func networkFailuresStopNewRequestsAndCanBeRetriedWithoutLosingMatches() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let tracks = (0..<10).map { track($0) }
        let fixture = Fixture(unavailable: true)
        let resolver = PersonalMusicVersionResolver(cacheURL: root.appending(path: "pairs.json")) { try await fixture.search($0, $1) }
        let filter = PersonalMusicVideoFilter()
        await filter.scan(tracks, using: resolver)
        #expect(filter.interrupted && filter.checked == 0 && !filter.isChecking)
        #expect(await fixture.visits.count == 3)
        await fixture.goOnline()
        await filter.scan(tracks, using: resolver, retry: true)
        #expect(!filter.interrupted && filter.checked == tracks.count)
        #expect(filter.matches.count == tracks.count - 1)

        let reopened = PersonalMusicVersionResolver(cacheURL: root.appending(path: "pairs.json")) { _, _ in
            Issue.record("Fresh matches and confirmed misses should be available offline")
            return []
        }
        await filter.scan(tracks, using: reopened)
        #expect(!filter.interrupted && filter.checked == tracks.count)
        #expect(filter.matches.count == tracks.count - 1)
    }
}
