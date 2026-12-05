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
    var playerControls = false
    var didInteract: () -> Void = {}

    @State private var savedForLater = false
    @State private var startingDownload = false

    var body: some View {
        Button {
            didInteract()
            let data = app.dataManager
            data.addToPlaylist(video, playlist: data.watchLaterPlaylist())
            refreshWatchLater()
            if savedForLater { app.toastManager.showSuccess(String(localized: "library.watchLater.saved")) }
        } label: {
            Label(savedForLater ? "library.watchLater.saved" : "library.watchLater",
                  systemImage: savedForLater ? "checkmark.circle.fill" : "clock")
        }
        .disabled(savedForLater)
        .accessibilityIdentifier("player.watchLater")
        .onChange(of: video.id, initial: true) { refreshWatchLater() }
        .onReceive(NotificationCenter.default.publisher(for: .playlistsDidChange)) { _ in refreshWatchLater() }

        let manager = app.downloadManager
        let item = manager.download(for: video.id)
        let state = OfflineSaveState(status: item?.status, preparing: startingDownload || manager.preparingBilingual.contains(video.id),
                                     progress: manager.downloadProgressByVideo[video.id])
        Button {
            didInteract()
            guard !startingDownload else { return }
            startingDownload = true
            Task {
                defer { startingDownload = false }
                if let existing = manager.download(for: video.id) {
                    if existing.status == .paused || existing.status == .failed { await manager.resume(existing) }
                } else {
                    await Self.download(video, in: app)
                }
            }
        } label: {
            Label(state.title(short: playerControls), systemImage: state.symbol)
        }
        .disabled(!state.canStart || video.isLive || video.isUpcoming)
        .accessibilityIdentifier("player.saveOffline")
    }

    private func refreshWatchLater() {
        savedForLater = app.dataManager.isInWatchLater(video)
    }

    static func download(_ video: Video, in app: AppEnvironment) async {
        do {
            if video.isFromMediaSource {
                try await app.downloadManager.autoEnqueueMediaSource(video, mediaSourcesManager: app.mediaSourcesManager,
                    webDAVClient: app.webDAVClient, smbClient: app.smbClient)
                return
            }
            let youtube = video.id.source == .global(provider: ContentSource.youtubeProvider)
            if youtube { app.instancesManager.prepareTopicPlayback(for: video) }
            guard let instance = app.instancesManager.instance(for: video) else {
                app.toastManager.showInfo(String(localized: "batchDownload.error.noInstance.subtitle"))
                return
            }
            if youtube { app.toastManager.showInfo(String(localized: "offline.preparing")) }
            let quality = app.downloadSettings.preferredDownloadQuality
            try await app.downloadManager.autoEnqueue(video, preferredQuality: quality == .ask ? .hd720p : quality,
                preferredAudioLanguage: app.settingsManager.preferredAudioLanguage,
                preferredSubtitlesLanguage: app.settingsManager.preferredSubtitlesLanguage,
                includeSubtitles: !youtube && app.downloadSettings.includeSubtitlesInAutoDownload,
                contentService: app.contentService, instance: instance, bilingualOffline: youtube)
            if app.downloadManager.download(for: video.id)?.status == .completed {
                app.toastManager.showSuccess(String(localized: "offline.ready"))
            }
        } catch { app.toastManager.showInfo(String(localized: "download.error.title"), subtitle: error.localizedDescription) }
    }
}

enum OfflineSaveState: Equatable {
    case available, preparing, queued, downloading(Int?), paused, failed, saved

    init(status: DownloadStatus?, preparing: Bool, progress: DownloadProgressInfo?) {
        switch status {
        case .none: self = preparing ? .preparing : .available
        case .queued: self = .queued
        case .downloading:
            if let progress, !progress.isIndeterminate, progress.progress.isFinite {
                self = .downloading(Int(100 * min(1, max(0, progress.progress))))
            } else {
                self = .downloading(nil)
            }
        case .paused: self = .paused
        case .failed: self = .failed
        case .completed: self = .saved
        }
    }

    var canStart: Bool { self == .available || self == .paused || self == .failed }

    func title(short: Bool) -> LocalizedStringKey {
        switch self {
        case .available: short ? "player.library.download" : "offline.save"
        case .preparing: short ? "player.library.preparing" : "offline.preparing"
        case .queued: "player.library.queued"
        case .downloading(let percent):
            if let percent { "player.library.downloading \(percent)" } else { "player.library.downloading" }
        case .paused: "player.library.resume"
        case .failed: "player.library.retry"
        case .saved: "offline.ready"
        }
    }

    var symbol: String {
        switch self {
        case .available: "arrow.down.circle"
        case .preparing, .queued: "hourglass"
        case .downloading: "arrow.down.circle.dotted"
        case .paused, .failed: "arrow.clockwise.circle"
        case .saved: "checkmark.circle.fill"
        }
    }
}

struct PlayerLibraryActions: View {
    let video: Video
    let app: AppEnvironment
    let didInteract: () -> Void
    let presentingSheet: (Bool) -> Void
    @State private var showTags = false

    var body: some View {
        LaterAndOfflineActions(video: video, app: app, playerControls: true, didInteract: didInteract)

        let data = app.dataManager
        let saved = data.isBookmarked(videoID: video.id.videoID)
        Button {
            didInteract()
            if saved {
                presentingSheet(true)
                showTags = true
            } else {
                data.addBookmark(for: video)
            }
        } label: {
            Label(saved ? "player.library.bookmarkedTags" : "player.library.bookmark",
                  systemImage: saved ? "bookmark.fill" : "bookmark")
        }
        .accessibilityIdentifier("player.bookmark")
        .contextMenu {
            if saved {
                Button(String(localized: "video.context.removeFromBookmarks"), role: .destructive) {
                    data.removeBookmark(for: video.id.videoID)
                }
            }
        }
        .sheet(isPresented: $showTags, onDismiss: { presentingSheet(false) }) {
            NavigationStack {
                Form {
                    if let bookmark = data.bookmark(for: video.id.videoID) {
                        TagInputView(tags: Binding(get: { bookmark.tags }, set: { tags in
                            data.updateBookmark(videoID: video.id.videoID, tags: tags, note: bookmark.note)
                        }), isFocused: true)
                    }
                }
                .navigationTitle(Text("videoInfo.bookmark.tags"))
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(String(localized: "common.done")) { showTags = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }

        PersonalMusicVersionButton(video: video, app: app, didInteract: didInteract, presentingOriginal: presentingSheet)
    }
}

struct SafariPlaylistDraft: Identifiable {
    let id = UUID()
    let rows: [YouTubeRecommendation]
}

struct RecommendationQueue {
    let videos: [Video]
    var sourceLabel: String?
    var queueSource: QueueSource?

    @MainActor func start(in app: AppEnvironment) {
        for video in videos { app.instancesManager.prepareTopicPlayback(for: video) }
        app.playerService.state.queueMode = .normal
        app.queueManager.playFromList(videos: videos, index: 0, queueSource: queueSource, sourceLabel: sourceLabel)
    }
}

struct RecommendationPlaylistEditor: View {
    let app: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    @State var videos: [Video]
    var returnToFeed = false
    var onSave: () -> Void = {}
    let playOnDismiss: (RecommendationQueue) -> Void
    @State private var title = ""
    @State private var destination: UUID?
    @State private var playlists: [LocalPlaylist] = []
    var body: some View {
        NavigationStack {
            List {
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
            .safeAreaInset(edge: .bottom, spacing: 0) {
                HStack {
                    Button(String(localized: "common.cancel"), role: .cancel) { dismiss() }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("arrange.cancel")
                    Spacer()
                    Button {
                        playOnDismiss(RecommendationQueue(videos: videos))
                        dismiss()
                    } label: {
                        Label("library.playQueue", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(videos.isEmpty || !app.queueManager.isQueueEnabled)
                    .accessibilityIdentifier("arrange.play")
                }
                .controlSize(.large)
                .padding(.horizontal)
                .padding(.vertical, 8)
                .background(.bar)
            }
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
        onSave()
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
