//
//  RecommendationLibrary.swift
//  Yattee
//
//  Save recommendation cards to the existing library and build ordered playlists.
//

#if os(iOS)
import SwiftUI

extension YouTubeRecommendation {
    var video: Video {
        Video.metadataUnavailable(for: id, title: title, publishedText: publishedText, viewLabel: viewLabel)
    }
}

struct RecommendationActions: View {
    let video: Video
    let app: AppEnvironment

    var body: some View {
        Menu {
            if app.queueManager.isQueueEnabled {
                Button { app.queueManager.playNext(video) } label: {
                    Label("video.context.playNext", systemImage: "text.line.first.and.arrowtriangle.forward")
                }
                Button { app.queueManager.addToQueue(video) } label: {
                    Label("video.context.addToQueue", systemImage: "text.append")
                }
            }
            LaterAndOfflineActions(video: video, app: app)
            let data = app.dataManager
            let bookmarked = data.isBookmarked(videoID: video.id.videoID)
            Button {
                if bookmarked { data.removeBookmark(for: video.id.videoID) }
                else { data.addBookmark(for: video) }
            } label: {
                Label(bookmarked ? String(localized: "video.context.removeFromBookmarks") : String(localized: "video.context.addToBookmarks"), systemImage: "bookmark")
            }
        } label: {
            Image(systemName: "ellipsis").frame(width: 44, height: 44)
        }
        .accessibilityLabel(Text("library.actions \(video.title)"))
    }

}

struct LaterAndOfflineActions: View {
    let video: Video
    let app: AppEnvironment
    var body: some View {
        let data = app.dataManager
        let downloads = app.downloadManager
        Button {
            data.addToPlaylist(video, playlist: data.watchLaterPlaylist())
            app.toastManager.showSuccess(String(localized: "library.watchLater.saved"))
        } label: { Label("library.watchLater", systemImage: "clock") }
        let preparing = downloads.preparingBilingual.contains(video.id)
        let downloaded = downloads.download(for: video.id).map { item in
            item.status == .completed
        } ?? false
        Button {
            Task { await Self.download(video, in: app) }
        } label: {
            Label(preparing ? String(localized: "offline.preparing") : downloaded ? String(localized: "offline.ready") : String(localized: "offline.save"), systemImage: "arrow.down.circle")
        }.disabled(preparing || downloaded || downloads.downloadingVideoIDs.contains(video.id))
    }

    static func download(_ video: Video, in app: AppEnvironment) async {
        app.instancesManager.prepareTopicPlayback(for: video)
        guard let instance = app.instancesManager.instance(for: video) else {
            app.toastManager.showInfo(String(localized: "batchDownload.error.noInstance.subtitle"))
            return
        }
        app.toastManager.showInfo(String(localized: "offline.preparing"))
        let quality = app.downloadSettings.preferredDownloadQuality
        do {
            try await app.downloadManager.autoEnqueue(video, preferredQuality: quality == .ask ? .hd720p : quality,
                preferredAudioLanguage: app.settingsManager.preferredAudioLanguage, preferredSubtitlesLanguage: nil,
                includeSubtitles: false, contentService: app.contentService, instance: instance, bilingualOffline: true)
            if let item = app.downloadManager.download(for: video.id), item.status == .completed {
                app.toastManager.showSuccess(String(localized: "offline.ready"))
            }
        } catch { app.toastManager.showInfo(String(localized: "download.error.title"), subtitle: error.localizedDescription) }
    }
}

struct SafariPlaylistDraft: Identifiable {
    let id = UUID()
    let rows: [YouTubeRecommendation]
}

struct RecommendationQueue {
    let videos: [Video]
    var sourceLabel: String?

    @MainActor func start(in app: AppEnvironment) {
        for video in videos { app.instancesManager.prepareTopicPlayback(for: video) }
        app.playerService.state.queueMode = .normal
        app.queueManager.playFromList(videos: videos, index: 0, queueSource: nil, sourceLabel: sourceLabel)
    }
}

struct RecommendationPlaylistEditor: View {
    let app: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    @State var videos: [Video]
    var returnToFeed = false
    let playOnDismiss: (RecommendationQueue) -> Void
    @State private var title = ""
    @State private var destination: UUID?
    @State private var playlists: [LocalPlaylist] = []
    var body: some View {
        NavigationStack {
            List {
                Button {
                    playOnDismiss(RecommendationQueue(videos: videos))
                    dismiss()
                } label: {
                    Label("library.playQueue", systemImage: "play.fill")
                }
                .disabled(videos.isEmpty || !app.queueManager.isQueueEnabled)
                DisclosureGroup("library.saveOptions") {
                    Picker("library.playlistDestination", selection: $destination) {
                        Text("library.newPlaylist").tag(nil as UUID?)
                        ForEach(playlists, id: \.id) { playlist in
                            Text(verbatim: playlist.title).tag(Optional(playlist.id))
                        }
                    }
                    if destination == nil {
                        TextField(String(localized: "library.playlistName"), text: $title)
                    }
                    if !returnToFeed {
                        Button(String(localized: "library.savePlay")) { save(play: true) }
                            .disabled(videos.isEmpty || !app.queueManager.isQueueEnabled)
                    }
                }
                Section {
                    ForEach(videos) { video in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: video.title)
                            VideoMetadataLine(video: video)
                        }
                    }
                    .onMove { videos.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { videos.remove(atOffsets: $0) }
                }
            }
            .environment(\.editMode, .constant(.active))
            .onAppear { playlists = app.dataManager.playlists() }
            .navigationTitle(Text("library.arrange"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(String(localized: "common.cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(String(localized: "common.save")) { save(play: false) }.disabled(videos.isEmpty) }
            }
        }
    }

    private func save(play: Bool) {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let data = app.dataManager
        let playlist: LocalPlaylist
        if let destination {
            guard let existing = data.playlist(forID: destination) else {
                playlists = data.playlists()
                self.destination = nil
                return
            }
            playlist = existing
        } else {
            playlist = data.createPlaylist(title: data.uniquePlaylistTitle(name.isEmpty ? String(localized: "library.newPlaylist") : name))
        }
        for video in videos { data.addToPlaylist(video, playlist: playlist) }
        if play {
            app.settingsManager.queueAutoPlayNext = true
            playOnDismiss(RecommendationQueue(videos: videos, sourceLabel: playlist.title))
        }
        dismiss()
        if play { return }
        if returnToFeed {
            app.toastManager.showSuccess(playlist.title)
        } else { app.navigationCoordinator.router.push(.playlist(.local(playlist.id, title: playlist.title))) }
    }
}

struct PlaylistOrderSheet: View {
    let playlist: LocalPlaylist
    let data: DataManager
    @State var items: [LocalPlaylistItem]
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                ForEach(items, id: \.id) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: item.title)
                        VideoMetadataLine(video: item.toVideo())
                    }
                }
                .onMove { items.move(fromOffsets: $0, toOffset: $1) }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle(Text("library.reorder"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(String(localized: "common.cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "common.save")) {
                        data.reorderPlaylist(playlist, itemIDs: items.map(\.id))
                        dismiss()
                    }
                }
            }
        }
    }
}
#endif
