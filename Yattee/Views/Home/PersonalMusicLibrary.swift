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

    private var filtered: [PersonalMusicTrack] {
        let tracks = PersonalMusicLibrary.tracks
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return tracks }
        return tracks.filter { [$0.title, $0.artist, $0.album].contains { $0.localizedStandardContains(term) } }
    }

    var body: some View {
        let rows = filtered
        List(rows) { track in
            if track.videoID != nil {
                Button {
                    guard let app, let start = rows.firstIndex(where: { $0.id == track.id }) else { return }
                    let videos = rows[start...].compactMap(\.video)
                    RecommendationQueue(videos: videos, sourceLabel: String(localized: "music.personal.title")).start(in: app)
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
        .navigationTitle(Text("music.personal.title"))
        .searchable(text: $query)
    }

    private func row(_ track: PersonalMusicTrack) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: track.title)
            Text(verbatim: [track.artist, track.album].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.subheadline).foregroundStyle(.secondary)
            if track.videoID == nil {
                Label("music.personal.original", systemImage: "music.note").font(.caption)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}
#endif
