//
//  YouTubeRecommendationShelf.swift
//  Yattee
//
//  The last recommendations the user imported from their YouTube Home page.
//

#if os(iOS)
import Foundation
import SwiftUI

struct YouTubeRecommendation: Codable, Identifiable, Equatable {
    let id: String
    let title: String

    static func decode(_ data: Data) -> [Self] {
        guard data.count <= 64_000, let rows = try? JSONDecoder().decode([Self].self, from: data) else { return [] }
        var seen = Set<String>()
        return rows.prefix(28).compactMap { item in
            guard item.id.utf8.count == 11, item.id.utf8.allSatisfy({
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
            }), !item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  item.title.count <= 180, seen.insert(item.id).inserted else { return nil }
            return item
        }
    }
}

@Observable @MainActor
final class YouTubeRecommendationStore {
    private static let key = "personalYouTubeHomeRecommendations"
    private static let safariKey = "personalYouTubeHomeFromSafari"
    private let defaults: UserDefaults
    private(set) var fromSafari: Bool
    private(set) var revision = 0
    var revealAfterImport = false
    private(set) var rows: [YouTubeRecommendation]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        fromSafari = defaults.bool(forKey: Self.safariKey)
        rows = YouTubeRecommendation.decode(defaults.data(forKey: Self.key) ?? Data())
    }

    func replace(with data: Data, fromSafari: Bool = false) -> Bool {
        let imported = YouTubeRecommendation.decode(data)
        guard !imported.isEmpty, let encoded = try? JSONEncoder().encode(imported) else { return false }
        revision += 1
        self.fromSafari = fromSafari
        revealAfterImport = fromSafari
        defaults.set(fromSafari, forKey: Self.safariKey)
        rows = imported
        defaults.set(encoded, forKey: Self.key)
        return true
    }

    func refresh(with data: Data) -> Bool {
        let incoming = YouTubeRecommendation.decode(data)
        // A partially hydrated Home should never evict a fuller saved page.
        guard incoming.count >= min(rows.count, 12) else { return false }
        return replace(with: data)
    }

    func clear() {
        revision += 1
        fromSafari = false
        revealAfterImport = false
        defaults.removeObject(forKey: Self.safariKey)
        rows = []
        defaults.removeObject(forKey: Self.key)
    }
}

struct YouTubeRecommendationShelf: View {
    @Environment(\.appEnvironment) private var environment
    @Environment(\.scenePhase) private var phase
    @AppStorage("openPersonalYouTubeHomeOnLaunch") private var refreshOnOpen = true
    @State private var selecting = false
    @State private var selectionSnapshot: [YouTubeRecommendation] = []
    @Environment(\.openURL) private var openURL
    @State private var picked: [YouTubeRecommendation] = []
    @State private var editingList = false
    @State private var accountPage = false
    @State private var refreshID = 0
    @State private var lastAttempt: Date?
    @State private var refreshing = false
    @State private var refreshFailed = false

    var body: some View {
        if UIDevice.current.userInterfaceIdiom == .pad, let environment, !environment.settingsManager.incognitoModeEnabled {
            let navigation = environment.navigationCoordinator
            let rows = selecting ? selectionSnapshot : navigation.youtubeRecommendations.rows
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("home.youtube.recommendations").font(.headline)
                    Spacer()
                    if refreshing { ProgressView().controlSize(.small) }
                    if selecting {
                        Button(String(localized: "common.cancel")) { selecting = false; picked = [] }
                        Button(String(localized: "library.arrange")) { editingList = true }.disabled(picked.isEmpty)
                    } else {
                        if !rows.isEmpty {
                            Button {
                                selectionSnapshot = rows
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
                                if navigation.youtubeRecommendations.fromSafari { openSafari() }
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
                if rows.isEmpty {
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
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            .accessibilityLabel(Text(verbatim: row.title))
                            .overlay(alignment: .bottomTrailing) {
                                if !selecting { RecommendationActions(video: row.video, app: environment) }
                            }
                        }
                    }
                }
                if refreshFailed { Text("home.youtube.refreshFailed").font(.footnote).foregroundStyle(.secondary) }
            }
            .padding(.horizontal).padding(.bottom)
            .task(id: RefreshRequest(number: refreshID, active: phase == .active && !selecting && !editingList && !accountPage && !navigation.personalHomePresented && !navigation.isPlayerExpanded && navigation.router.selection == .home, automatic: refreshOnOpen)) {
                guard phase == .active, !selecting, !editingList, !accountPage, !navigation.personalHomePresented, !navigation.isPlayerExpanded, navigation.router.selection == .home else { return }
                let manual = refreshID != 0 && refreshID != lastManualRequest
                guard !navigation.youtubeRecommendations.fromSafari else { return }
                guard manual || (refreshOnOpen && (lastAttempt?.timeIntervalSinceNow ?? -.infinity) < -600) else { return }
                lastManualRequest = refreshID
                lastAttempt = .now
                refreshing = true
                defer { refreshing = false }
                let revision = navigation.youtubeRecommendations.revision
                let data = await YouTubeHomeFeed().fetch(interactive: false)
                guard !Task.isCancelled, !selecting, !editingList, revision == navigation.youtubeRecommendations.revision, !environment.settingsManager.incognitoModeEnabled else { return }
                let updated = data.map { navigation.youtubeRecommendations.refresh(with: $0) } ?? false
                refreshFailed = manual && !updated
            }
            .sheet(isPresented: $editingList, onDismiss: { selecting = false; picked = [] }) {
                RecommendationPlaylistEditor(app: environment, videos: picked.map(\.video))
            }
            .sheet(isPresented: $accountPage, onDismiss: {
                if importAfterDismiss {
                    importAfterDismiss = false
                    openSafari()
                }
            }) {
                YouTubeFeedConnection { data in
                    if !environment.settingsManager.incognitoModeEnabled {
                        _ = navigation.youtubeRecommendations.replace(with: data)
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
    let connected: (Data) -> Void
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
            if let data = await feed.fetch(interactive: true), !Task.isCancelled { connected(data) }
        }
    }
}
#endif
