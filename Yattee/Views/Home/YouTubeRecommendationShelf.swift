//
//  YouTubeRecommendationShelf.swift
//  Yattee
//
//  The last recommendations the user imported from their YouTube Home page.
//

#if os(iOS)
import Foundation
import SwiftUI

struct YouTubeRecommendation: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    var publishedText: String?
    var viewLabel: String?

    static let pageSize = 150

    static func decode(_ data: Data, maxBytes: Int = 220_000) -> [Self] {
        guard data.count <= maxBytes, let rows = try? JSONDecoder().decode([Self].self, from: data) else { return [] }
        var seen = Set<String>()
        return rows.compactMap { item in
            guard item.id.utf8.count == 11, item.id.utf8.allSatisfy({
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
            }), !item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  item.title.count <= 180, item.title.utf8.count <= 720, seen.insert(item.id).inserted else { return nil }
            var row = item
            row.publishedText = item.publishedText.map { String($0.prefix(64)) }
            row.viewLabel = item.viewLabel.map { String($0.prefix(64)) }
            return row
        }
    }
}

@Observable @MainActor
final class YouTubeRecommendationStore {
    private static let key = "personalYouTubeHomeRecommendations"
    private static let remainderKey = "personalYouTubeHomeSafariRemainder"
    private static let safariKey = "personalYouTubeHomeFromSafari"
    private static let pendingSafariKey = "personalYouTubeHomeSafariPagePlacement"
    let memory: DiscoveryMemory
    private(set) var pendingPlaybackPage: [YouTubeRecommendation] = []
    private var playbackFeed: YouTubeHomeFeed?
    private let defaults: UserDefaults
    private(set) var fromSafari: Bool
    private(set) var revision = 0
    private(set) var feed: YouTubeHomeFeed?
    private var safariRemainder: [YouTubeRecommendation]
    private var prependSafariPage = false
    var awaitingSafariPage = false {
        didSet { if !awaitingSafariPage { defaults.removeObject(forKey: Self.pendingSafariKey) } }
    }
    private(set) var lastAppendCount: Int?
    var revealAfterImport = false
    private(set) var rows: [YouTubeRecommendation]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        memory = DiscoveryMemory(defaults: defaults)
        fromSafari = defaults.bool(forKey: Self.safariKey)
        safariRemainder = YouTubeRecommendation.decode(defaults.data(forKey: Self.remainderKey) ?? Data())
        rows = YouTubeRecommendation.decode(defaults.data(forKey: Self.key) ?? Data(), maxBytes: 1_500_000)
        if fromSafari, let placement = defaults.string(forKey: Self.pendingSafariKey) {
            awaitingSafariPage = true
            prependSafariPage = placement == "front"
        }
    }

    func replace(with data: Data, fromSafari: Bool = false, feed: YouTubeHomeFeed? = nil) -> Bool {
        var imported = YouTubeRecommendation.decode(data)
        guard !imported.isEmpty else { return false }
        if fromSafari, self.fromSafari, awaitingSafariPage {
            awaitingSafariPage = false
            let seen = Set(rows.map(\.id))
            safariRemainder = imported.filter { !seen.contains($0.id) }
            appendSafariPage()
            return true
        }
        if fromSafari, self.fromSafari {
            let previous = Set((rows + safariRemainder).map(\.id))
            let unseen = imported.filter { !previous.contains($0.id) }
            if unseen.isEmpty {
                // Re-sharing an unchanged first page must not discard pages already loaded.
                revealAfterImport = true
                lastAppendCount = 0
                revision += 1
                return true
            }
            imported = unseen + imported.filter { previous.contains($0.id) }
        }
        pendingPlaybackPage = []
        playbackFeed = nil
        self.feed = feed
        awaitingSafariPage = false
        lastAppendCount = nil
        revision += 1
        self.fromSafari = fromSafari
        revealAfterImport = fromSafari
        defaults.set(fromSafari, forKey: Self.safariKey)
        rows = Array(imported.prefix(YouTubeRecommendation.pageSize))
        safariRemainder = fromSafari ? Array(imported.dropFirst(YouTubeRecommendation.pageSize)) : []
        persistRows()
        return true
    }

    func refresh(with data: Data, feed: YouTubeHomeFeed? = nil) -> Bool {
        let incoming = YouTubeRecommendation.decode(data)
        // A partially hydrated Home should never evict a fuller saved page.
        guard !incoming.isEmpty, incoming.count >= min(rows.count, 12) else { return false }
        if !fromSafari, incoming.count < rows.count,
           rows.prefix(incoming.count).map(\.id) == incoming.map(\.id) {
            // The fresh page has the same beginning. Keep previously loaded continuations.
            rows.replaceSubrange(0..<incoming.count, with: incoming)
            self.feed = feed
            lastAppendCount = nil
            revision += 1
            persistRows()
            return true
        }
        return replace(with: data, feed: feed)
    }

    func preparePlaybackPage(order: ([YouTubeRecommendation]) -> [YouTubeRecommendation], watched: (Set<String>) -> Set<String>, stillEligible: @MainActor () -> Bool) async {
        guard !rows.isEmpty, !fromSafari, pendingPlaybackPage.isEmpty, stillEligible() else { return }
        let startRevision = revision
        let source = YouTubeHomeFeed()
        let excluded = Set(rows.map(\.id)).union(memory.suppressed())
        let result = await source.nextPage(excluding: excluded, continueLoading: stillEligible, watched: watched)
        guard !Task.isCancelled, stillEligible(), startRevision == revision,
              !fromSafari, case let .added(newRows) = result else { return }
        playbackFeed = source
        pendingPlaybackPage = order(newRows)
    }

    func revealPlaybackPage() {
        if let playbackFeed, !pendingPlaybackPage.isEmpty {
            let next = pendingPlaybackPage
            self.playbackFeed = nil
            pendingPlaybackPage = []
            useFreshPage(next, feed: playbackFeed)
        } else if fromSafari, !safariRemainder.isEmpty {
            requestSafariPage(prepend: true)
        }
    }

    func useFreshPage(_ candidates: [YouTubeRecommendation], feed: YouTubeHomeFeed) {
        self.feed = feed
        append(candidates, prepend: true)
    }

    func continuationFeed() -> YouTubeHomeFeed {
        if let feed { return feed }
        let newFeed = YouTubeHomeFeed()
        feed = newFeed
        return newFeed
    }

    func requestSafariPage(prepend: Bool = false) {
        prependSafariPage = prepend
        if safariRemainder.isEmpty {
            defaults.set(prepend ? "front" : "end", forKey: Self.pendingSafariKey)
            awaitingSafariPage = true
        } else {
            appendSafariPage()
        }
    }

    private func appendSafariPage() {
        let next = Array(safariRemainder.prefix(YouTubeRecommendation.pageSize))
        safariRemainder.removeFirst(next.count)
        append(next, prepend: prependSafariPage)
        prependSafariPage = false
    }

    func append(_ candidates: [YouTubeRecommendation], prepend: Bool = false) {
        var seen = Set(rows.map(\.id))
        let newRows = candidates.filter { seen.insert($0.id).inserted }.prefix(YouTubeRecommendation.pageSize)
        if prepend { rows.insert(contentsOf: newRows, at: 0) }
        else { rows.append(contentsOf: newRows) }
        lastAppendCount = newRows.count
        revision += 1
        persistRows()
    }

    private func persistRows() {
        // Keep UserDefaults bounded on long sessions. All pages remain selectable in memory.
        if safariRemainder.isEmpty {
            defaults.removeObject(forKey: Self.remainderKey)
        } else if let data = try? JSONEncoder().encode(safariRemainder) {
            defaults.set(data, forKey: Self.remainderKey)
        }
        if let data = try? JSONEncoder().encode(Array(rows.prefix(1000))) { defaults.set(data, forKey: Self.key) }
    }

    func clear() {
        playbackFeed = nil
        pendingPlaybackPage = []
        revision += 1
        fromSafari = false
        awaitingSafariPage = false
        lastAppendCount = nil
        feed = nil
        revealAfterImport = false
        safariRemainder = []
        defaults.removeObject(forKey: Self.remainderKey)
        defaults.removeObject(forKey: Self.safariKey)
        rows = []
        defaults.removeObject(forKey: Self.key)
    }
}

struct YouTubeRecommendationShelf: View {
    @Environment(\.appEnvironment) private var environment
    @Environment(\.scenePhase) private var phase
    @AppStorage("openPersonalYouTubeHomeOnLaunch") private var refreshOnOpen = true
    @State private var omitted = Set<String>()
    @State private var lastHidden: String?
    @State private var selecting = false
    @State private var pageRequest: UUID?
    @State private var pageMessage: LocalizedStringKey?
    @Environment(\.openURL) private var openURL
    @State private var picked: [YouTubeRecommendation] = []
    @State private var editingList = false
    @State private var pendingQueue: RecommendationQueue?
    @State private var accountPage = false
    @State private var refreshID = 0
    @State private var lastAttempt: Date?
    @State private var refreshing = false
    @State private var refreshFailed = false

    var body: some View {
        if let environment, !environment.settingsManager.incognitoModeEnabled {
            let navigation = environment.navigationCoordinator
            let store = navigation.youtubeRecommendations
            let rows = store.rows.filter { !omitted.contains($0.id) }
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("home.youtube.recommendations").font(.headline)
                    Spacer()
                    if refreshing { ProgressView().controlSize(.small) }
                    if selecting {
                        Button(String(localized: "common.cancel")) { endSelection(in: store) }
                        Button(String(localized: "library.arrange")) { pageRequest = nil; editingList = true }.disabled(picked.isEmpty)
                    } else {
                        if !rows.isEmpty {
                            Button {
                                pageMessage = nil
                                pageRequest = nil
                                picked = []
                                selecting = true
                            } label: {
                                Label("home.youtube.selectVideos", systemImage: "checklist")
                            }.buttonStyle(.bordered)
                        }
                        Menu {
                            Button(String(localized: "library.watchLater")) {
                                let list = environment.dataManager.watchLaterPlaylist()
                                navigation.router.push(.playlist(.local(list.id, title: list.title)))
                            }
                            Button(String(localized: "home.playlists.title")) { navigation.router.push(.playlists) }
                            Button(String(localized: "tabs.bookmarks")) { navigation.router.push(.bookmarks) }
                            Button(String(localized: "tabs.downloads")) { navigation.router.push(.downloads) }
                            Divider()
                            Button(String(localized: "home.youtube.refresh")) {
                                if store.fromSafari {
                                    store.requestSafariPage(prepend: true)
                                    if store.awaitingSafariPage {
                                        pageMessage = "home.youtube.continueSafari"
                                        openSafari()
                                    }
                                }
                                else { refreshID += 1 }
                            }
                            Button(String(localized: "home.youtube.connect")) { accountPage = true }
                            Button(String(localized: "home.youtube.import")) { openSafari() }
                            Button(String(localized: "home.youtube.clear"), role: .destructive) {
                                lastAttempt = .now
                                navigation.youtubeRecommendations.clear()
                            }
                        } label: { Image(systemName: "ellipsis.circle").frame(width: 44, height: 44) }
                        .accessibilityLabel(Text("home.youtube.recommendations"))
                    }
                }
                if let lastHidden {
                    Button("discovery.undoHide") {
                        store.memory.setHidden(lastHidden, false)
                        omitted.remove(lastHidden)
                        self.lastHidden = nil
                    }
                }
                if store.rows.isEmpty {
                    Button(String(localized: "home.youtube.openSafari")) {
                        openSafari()
                    }.buttonStyle(.borderedProminent)
                    Text("home.youtube.safariSteps").font(.footnote).foregroundStyle(.secondary)
                    Button(String(localized: "home.youtube.connect")) { accountPage = true }
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 16)], alignment: .leading, spacing: 18) {
                        ForEach(rows) { row in
                            Button {
                                if selecting {
                                    if let i = picked.firstIndex(where: { $0.id == row.id }) { picked.remove(at: i) }
                                    else { picked.append(row) }
                                    return
                                }
                                guard let url = URL(string: "https://www.youtube.com/watch?v=" + row.id) else { return }
                                navigation.openYouTubeRecommendation(url, in: environment)
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Color.clear.aspectRatio(16.0 / 9, contentMode: .fit)
                                        .overlay {
                                            AsyncImage(url: URL(string: "https://i.ytimg.com/vi/" + row.id + "/mqdefault.jpg")) { image in
                                                image.resizable().scaledToFill()
                                            } placeholder: { Rectangle().fill(.quaternary) }
                                        }.clipShape(RoundedRectangle(cornerRadius: 8))
                                        .overlay(alignment: .topTrailing) {
                                            if selecting {
                                                if let i = picked.firstIndex(where: { $0.id == row.id }) {
                                                    Text(verbatim: String(i+1)).bold().padding(7).background(.regularMaterial, in: Circle()).padding(5)
                                                } else { Image(systemName: "circle").padding(7).background(.regularMaterial, in: Circle()).padding(5) }
                                            }
                                        }
                                    Text(verbatim: row.title).font(.subheadline).lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
                                        .padding(.trailing, selecting ? 0 : 42).frame(maxWidth: .infinity, alignment: .leading)
                                    VideoMetadataLine(video: row.video)
                                        .padding(.trailing, selecting ? 0 : 42)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            .onScrollVisibilityChange(threshold: 0.6) { visible in
                                if visible, !selecting, !editingList, !accountPage, !navigation.isPlayerExpanded,
                                   phase == .active, !environment.settingsManager.incognitoModeEnabled {
                                    store.memory.glimpse(row.id)
                                }
                            }
                            .contextMenu {
                                if !selecting {
                                    Button("discovery.hide", systemImage: "eye.slash") {
                                        store.memory.setHidden(row.id, true)
                                        lastHidden = row.id
                                        omitted.insert(row.id)
                                    }
                                }
                            }
                            .accessibilityLabel(Text(verbatim: row.title))
                            .accessibilityValue(Text(verbatim: row.video.cardMetadata ?? ""))
                            .overlay(alignment: .bottomTrailing) {
                                if !selecting { RecommendationActions(video: row.video, app: environment) }
                            }
                        }
                    }
                }
                if !store.rows.isEmpty {
                    Button {
                        pageMessage = nil
                        if store.fromSafari {
                            store.requestSafariPage()
                            if store.awaitingSafariPage {
                                pageMessage = "home.youtube.continueSafari"
                                openSafari()
                            }
                        } else {
                            pageRequest = UUID()
                        }
                    } label: {
                        HStack {
                            if pageRequest != nil { ProgressView().controlSize(.small) }
                            Text("home.youtube.loadMore \(YouTubeRecommendation.pageSize)")
                        }.frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(pageRequest != nil || refreshing)
                    if let pageMessage { Text(pageMessage).font(.footnote).foregroundStyle(.secondary) }
                }
                if refreshFailed { Text("home.youtube.refreshFailed").font(.footnote).foregroundStyle(.secondary) }
            }
            .padding(.horizontal).padding(.bottom)
            .task(id: RefreshRequest(number: refreshID, active: phase == .active && pageRequest == nil && !selecting && !editingList && !accountPage && !navigation.personalHomePresented && !navigation.isPlayerExpanded && navigation.router.selection == .home, automatic: refreshOnOpen)) {
                guard phase == .active, pageRequest == nil, !selecting, !editingList, !accountPage, !navigation.personalHomePresented, !navigation.isPlayerExpanded, navigation.router.selection == .home else { return }
                let manual = refreshID != 0 && refreshID != lastManualRequest
                guard !navigation.youtubeRecommendations.fromSafari else { return }
                guard manual || (refreshOnOpen && (lastAttempt?.timeIntervalSinceNow ?? -.infinity) < -600) else { return }
                lastManualRequest = refreshID
                lastAttempt = .now
                refreshing = true
                defer { refreshing = false }
                let revision = navigation.youtubeRecommendations.revision
                let feed = YouTubeHomeFeed()
                if !store.rows.isEmpty {
                    let more = await feed.nextPage(excluding: Set(store.rows.map(\.id)).union(store.memory.suppressed()), watched: environment.dataManager.watchedYouTubeIDs(among:))
                    guard !Task.isCancelled, revision == store.revision, !environment.settingsManager.incognitoModeEnabled else { return }
                    refreshFailed = false
                    switch more {
                    case let .added(candidates):
                        store.useFreshPage(candidates, feed: feed)
                    case .duplicates:
                        if manual { pageMessage = "home.youtube.noMore" }
                    case .timedOut, .unavailable:
                        refreshFailed = manual
                    }
                } else {
                    let data = await feed.fetch(interactive: false, excluding: store.memory.suppressed(), watched: environment.dataManager.watchedYouTubeIDs(among:))
                    guard !Task.isCancelled, revision == store.revision, !environment.settingsManager.incognitoModeEnabled else { return }
                    let updated = data.map { store.refresh(with: $0, feed: feed) } ?? false
                    refreshFailed = manual && !updated
                }
            }
            .task(id: pageRequest) {
                guard let request = pageRequest else { return }
                let revision = store.revision
                let more = await store.continuationFeed().nextPage(excluding: Set(store.rows.map(\.id)).union(store.memory.suppressed()), watched: environment.dataManager.watchedYouTubeIDs(among:))
                guard !Task.isCancelled, pageRequest == request else { return }
                pageRequest = nil
                guard store.revision == revision, !environment.settingsManager.incognitoModeEnabled else { return }
                switch more {
                case let .added(rows): store.append(rows)
                case .duplicates: pageMessage = "home.youtube.duplicates"
                case .timedOut: pageMessage = "home.youtube.pageTimedOut"
                case .unavailable: pageMessage = "home.youtube.moreFailed"
                }
            }
            .onAppear {
                if !selecting {
                    if !store.pendingPlaybackPage.isEmpty { store.revealPlaybackPage() }
                    applyFilters(store, app: environment)
                }
            }
            .onDisappear { store.memory.flush() }
            .onChange(of: phase) { if phase != .active { store.memory.flush() } }
            .onChange(of: navigation.isPlayerExpanded) { _, expanded in
                guard !expanded, !selecting, !editingList else { return }
                store.revealPlaybackPage()
                applyFilters(store, app: environment)
            }
            .onChange(of: store.revision) {
                if !selecting { applyFilters(store, app: environment) }
                if let count = store.lastAppendCount {
                    pageMessage = count == 0 ? "home.youtube.noMore" : "home.youtube.added \(count)"
                } else if selecting {
                    endSelection(in: store)
                }
            }
            .sheet(isPresented: $editingList, onDismiss: {
                if pendingQueue != nil { endSelection(in: store) }
                pendingQueue?.start(in: environment)
                pendingQueue = nil
            }) {
                RecommendationPlaylistEditor(app: environment, videos: picked.map(\.video), onSave: { endSelection(in: store) }) { pendingQueue = $0 }
            }
            .sheet(isPresented: $accountPage, onDismiss: {
                if importAfterDismiss {
                    importAfterDismiss = false
                    openSafari()
                }
            }) {
                YouTubeFeedConnection(excluded: store.memory.suppressed(), watched: environment.dataManager.watchedYouTubeIDs(among:)) { data, feed in
                    if !environment.settingsManager.incognitoModeEnabled {
                        _ = navigation.youtubeRecommendations.replace(with: data, feed: feed)
                        refreshFailed = false
                    }
                    accountPage = false
                } useSafari: {
                    importAfterDismiss = true
                    accountPage = false
                }
            }
        }
    }
    private func applyFilters(_ store: YouTubeRecommendationStore, app: AppEnvironment) {
        omitted = store.memory.suppressed().union(app.dataManager.watchedYouTubeIDs(among: Set(store.rows.map(\.id))))
    }

    private func endSelection(in store: YouTubeRecommendationStore) {
        pageRequest = nil
        store.awaitingSafariPage = false
        pageMessage = nil
        selecting = false
        picked = []
    }

    private func openSafari() {
        if let url = URL(string: "https://www.youtube.com/") { openURL(url) }
    }

    @State private var lastManualRequest = 0
    @State private var importAfterDismiss = false
    private struct RefreshRequest: Equatable { let number: Int; let active: Bool; let automatic: Bool }
}

private struct YouTubeFeedConnection: View {
    @State private var feed = YouTubeHomeFeed()
    @Environment(\.dismiss) private var dismiss
    let excluded: Set<String>
    let watched: (Set<String>) -> Set<String>
    let connected: (Data, YouTubeHomeFeed) -> Void
    let useSafari: () -> Void
    var body: some View {
        NavigationStack {
            YouTubeHomeAccountPage(feed: feed)
                .navigationTitle("YouTube")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(String(localized: "common.done")) { dismiss() } }
                    ToolbarItem(placement: .primaryAction) { Button(String(localized: "home.youtube.import")) { useSafari() } }
                }
        }.task {
            if let data = await feed.fetch(interactive: true, excluding: excluded, watched: watched), !Task.isCancelled { connected(data, feed) }
        }
    }
}
#endif
