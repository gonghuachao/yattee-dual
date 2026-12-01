import Foundation
import Testing
@testable import Yattee

struct PersonalMusicLibraryTests {
    @Test func originalRecordingMatchesDeviceMetadataAcrossDifferentLibraryIDs() {
        let track = PersonalMusicTrack(id: "01", title: "Example", artist: "Artist", album: "Live", seconds: 242, videoID: nil)
        #expect(track.sameRecording(title: "example", artist: "Artist", album: "Live", seconds: 242.7))
        #expect(!track.sameRecording(title: "example", artist: "Artist", album: "Studio", seconds: 242))
        #expect(!track.sameRecording(title: "example", artist: "Artist", album: "Live", seconds: 246))
    }

    @Test func personalCatalogSurvivesGenericUpdateAndRejectsInvalidReplacement() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let bundled = root.appending(path: "test.json")
        let saved = root.appending(path: "data/library.json")
        let entries = ["first", "second", "third"].map {
            PersonalMusicTrack(id: $0, title: "Song", artist: "Artist", album: "Album", seconds: 120,
                               videoID: $0 == "second" ? nil : "abc123def45")
        }
        #expect(PersonalMusicLibrary.load(bundled: nil, saved: saved).isEmpty)
        try JSONEncoder().encode(entries).write(to: bundled)
        #expect(PersonalMusicLibrary.load(bundled: bundled, saved: saved).map(\.id) == entries.map(\.id))
        let restored = PersonalMusicLibrary.load(bundled: nil, saved: saved)
        #expect(restored.compactMap(\.video).count == 2)
        #expect(restored.first?.video?.id == .global("abc123def45"))
        try JSONEncoder().encode([entries[0], entries[0]]).write(to: bundled)
        #expect(PersonalMusicLibrary.load(bundled: bundled, saved: saved).map(\.id) == entries.map(\.id))
    }
}
