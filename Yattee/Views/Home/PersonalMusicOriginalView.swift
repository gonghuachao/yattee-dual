#if os(iOS)
import MediaPlayer
import SwiftUI

struct PersonalMusicOriginalView: View {
    let track: PersonalMusicTrack
    @Environment(\.appEnvironment) private var app
    @State private var state: StateOfPlayer = .loading
    @State private var isPlaying = false
    @State private var ownsQueue = false

    private enum StateOfPlayer { case loading, ready, denied, missing, failed }
    private var player: MPMusicPlayerController { .applicationQueuePlayer }

    var body: some View {
        List {
            Section {
                Text(verbatim: track.title).font(.headline)
                Text(verbatim: [track.artist, track.album].filter { !$0.isEmpty }.joined(separator: " · "))
                    .foregroundStyle(.secondary)
                switch state {
                case .loading:
                    ProgressView()
                case .ready:
                    Button {
                        if player.playbackState == .playing { player.pause() } else { player.play() }
                    } label: {
                        if isPlaying { Label("music.personal.pause", systemImage: "pause.fill") }
                        else { Label("music.personal.play", systemImage: "play.fill") }
                    }
                case .denied:
                    Text("music.personal.denied")
                case .missing:
                    Text("music.personal.missing")
                case .failed:
                    Text("music.personal.failed")
                }
            }
            NavigationLink {
                SearchView(initialQuery: [track.title, track.artist].joined(separator: " "))
            } label: {
                Label("music.personal.find", systemImage: "magnifyingglass")
            }
        }
        .navigationTitle(Text("music.personal.original"))
        .task { await playOriginal() }
        .onAppear { player.beginGeneratingPlaybackNotifications() }
        .onDisappear {
            if ownsQueue {
                player.stop()
                ownsQueue = false
            }
            player.endGeneratingPlaybackNotifications()
        }
        .onReceive(NotificationCenter.default.publisher(for: .MPMusicPlayerControllerPlaybackStateDidChange, object: player)) { _ in
            isPlaying = player.playbackState == .playing
        }
    }

    @MainActor private func playOriginal() async {
        // The catalog and YouTube playback work without touching the device library.
        var access = MPMediaLibrary.authorizationStatus()
        if access == .notDetermined {
            access = await withCheckedContinuation { continuation in
                MPMediaLibrary.requestAuthorization { continuation.resume(returning: $0) }
            }
        }
        guard !Task.isCancelled else { return }
        guard access == .authorized else { state = .denied; return }
        let query = MPMediaQuery.songs()
        let items = query.items ?? []
        let libraryID = UInt64(track.id, radix: 16)
        let item = items.first {
            $0.persistentID == libraryID && abs($0.playbackDuration - TimeInterval(track.seconds)) < 3
        } ?? items.first {
            track.sameRecording(title: $0.title, artist: $0.artist, album: $0.albumTitle, seconds: $0.playbackDuration)
        }
        guard let item else { state = .missing; return }
        app?.playerService.pause()
        state = .loading
        ownsQueue = true
        player.setQueue(with: MPMediaItemCollection(items: [item]))
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                player.prepareToPlay { error in
                    if let error { continuation.resume(throwing: error) }
                    else { continuation.resume() }
                }
            }
            guard !Task.isCancelled else { return }
            player.play()
            isPlaying = player.playbackState == .playing
            state = .ready
        } catch {
            guard !Task.isCancelled else { return }
            state = .failed
        }
    }
}
#endif
