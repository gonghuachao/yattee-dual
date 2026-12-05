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
