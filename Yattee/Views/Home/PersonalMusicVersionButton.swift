//
//  PersonalMusicVersionButton.swift
//  Yattee
//
//  Switch the current recording without rebuilding its queue.
//

#if os(iOS)
import MediaPlayer
import SwiftUI

extension PersonalMusicVersions {
    @MainActor func open(_ id: String, in app: AppEnvironment) {
        let video = track.video(withID: id)
        app.instancesManager.prepareTopicPlayback(for: video)
        app.playerService.openVideo(video, startTime: 0, forceStartTime: true, showMusicVideo: id == musicVideoID)
    }
}

struct PersonalMusicVersionButton: View {
    let video: Video
    let app: AppEnvironment
    let didInteract: () -> Void
    let presentingOriginal: (Bool) -> Void
    @State private var versions: PersonalMusicVersions?
    @State private var originalSheet: PersonalMusicTrack?

    var body: some View {
        HStack(spacing: 0) {
            if let versions, versions.includes(video.id.videoID) {
                let isMV = video.id.videoID == versions.musicVideoID
                Button {
                    guard app.playerService.state.currentVideo?.id == video.id else { return }
                    didInteract()
                    if !isMV {
                        versions.open(versions.musicVideoID, in: app)
                    } else if let original = versions.originalID {
                        versions.open(original, in: app)
                    } else {
                        presentingOriginal(true)
                        originalSheet = versions.track
                    }
                } label: {
                    Text(isMV ? String(localized: "music.version.original") : String(localized: "music.version.mv"))
                        .font(.subheadline.weight(.semibold))
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("player.musicVersion")
            }
        }
        .task(id: video.id) {
            versions = nil
            guard video.id.source == .global(provider: ContentSource.youtubeProvider) else { return }
            let result = await PersonalMusicVersionResolver.shared.versions(forVideo: video.id.videoID, tracks: PersonalMusicLibrary.tracks)
            guard !Task.isCancelled, let result else { return }
            if result.originalID == nil, PersonalMusicOriginalView.deviceItem(for: result.track) == nil { return }
            versions = result
        }
        .sheet(item: $originalSheet, onDismiss: { presentingOriginal(false) }) { track in
            NavigationStack {
                PersonalMusicOriginalView(track: track, onOpenMusicVideo: { originalSheet = nil })
            }
        }
    }
}
#endif
