//
//  TopicRecommendationsView.swift
//  Yattee
//
//  iPad sidebar topics, manual refresh and native playback actions.
//

#if os(iOS)
import SwiftUI

struct TopicSidebarSection: View {
    let store: TopicRecommendationStore
    let router: NavigationRouter
    @State private var adding = false

    var body: some View {
        Section(String(localized: "topics.title")) {
            ForEach(store.topics) { topic in
                NavigationLink(value: SidebarItem.recommendationTopic(topic.id)) {
                    Label(topic.name, systemImage: "text.magnifyingglass")
                }
            }
            Button {
                adding = true
            } label: {
                Label("topics.add", systemImage: "plus")
            }
            .accessibilityIdentifier("topic.add")
        }
        .sheet(isPresented: $adding) {
            TopicNameEditor(store: store, topicID: nil, name: "") { name in
                if let id = store.add(name) { router.select(.recommendationTopic(id)) }
            }
        }
    }
}

private struct TopicNameEditor: View {
    let store: TopicRecommendationStore
    let topicID: UUID?
    @State var name: String
    let save: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                TextField(String(localized: "topics.name"), text: $name)
                    .accessibilityIdentifier("topic.name")
                    .focused($focused)
                    .submitLabel(.done)
                    .onSubmit { finish() }
            }
            .navigationTitle(topicID == nil ? String(localized: "topics.add") : String(localized: "topics.rename"))
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { focused = true }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "common.cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "common.save")) { finish() }
                        .disabled(store.validName(name, editing: topicID) == nil)
                        .accessibilityIdentifier("topic.save")
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func finish() {
        guard let value = store.validName(name, editing: topicID) else { return }
        save(value)
        dismiss()
    }
}

struct TopicRecommendationsView: View {
    let id: UUID
    let app: AppEnvironment
    @State private var renaming = false
    @State private var direction = ""
    @State private var omitted = Set<String>()
    @State private var choosing = false
    @State private var picked = [Video]()
    @State private var arranging = false
    @State private var pendingQueue: RecommendationQueue?
    @AppStorage("discovery.useInterests") private var useInterests = true
    @Environment(\.locale) private var locale
    @Environment(\.miniPlayerBottomClearance) private var playerClearance

    private var store: TopicRecommendationStore { app.navigationCoordinator.topicRecommendations }
    private var instance: Instance {
        app.instancesManager.instance(for: .global(provider: ContentSource.youtubeProvider)) ?? TopicRecommendations.publicInstance
    }

    var body: some View {
        if let topic = store.topics.first(where: { $0.id == id }) {
            let visible = topic.results.filter { !omitted.contains($0.id.videoID) }
            List {
                Section {
                    TextField("discovery.direction", text: $direction, axis: .vertical)
                        .lineLimit(1...3)
                    if let current = app.playerService.state.currentVideo, current.id == .global(current.id.videoID) {
                        Button("discovery.fromCurrent", systemImage: "sparkle.magnifyingglass") {
                            direction = String(localized: "discovery.related \(current.title)")
                        }
                    }
                    Toggle("discovery.useInterests", isOn: $useInterests)
                } footer: { Text("discovery.interestExplanation") }
                Section {
                    Picker("topics.model", selection: Binding(get: { topic.model }, set: { store.setModel($0, for: id) })) {
                        ForEach(TopicModel.allCases, id: \.self) { model in Text(verbatim: model.rawValue).tag(model) }
                    }
                    .accessibilityIdentifier("topic.model")
                    Button {
                        Task { await refresh() }
                    } label: {
                        HStack {
                            Text("topics.refresh")
                            if store.pending[id] != nil { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(store.pending[id] != nil || choosing || app.settingsManager.incognitoModeEnabled)
                    .accessibilityIdentifier("topic.refresh")
                } footer: {
                    if topic.isTalks {
                        Text("topics.talksSource \(instance.displayName)")
                    } else {
                        Text("topics.source \(instance.displayName)")
                    }
                }
                if let error = store.errors[id] {
                    Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
                }
                if !visible.isEmpty {
                    Section {
                        HStack {
                            Button(choosing ? String(localized: "common.cancel") : String(localized: "home.youtube.selectVideos")) {
                                choosing.toggle()
                                picked = []
                            }
                            Spacer()
                            if choosing {
                                Button("library.arrange") { arranging = true }.disabled(picked.isEmpty)
                            }
                        }
                        ForEach(visible) { result in
                            row(result)
                        }
                    } header: {
                        if let date = topic.refreshedAt {
                            let timestamp = date.formatted(date: .abbreviated, time: .shortened)
                            if let model = topic.rankedBy { Text("topics.ranked \(model.rawValue) \(timestamp)") }
                            else { Text("topics.searched \(timestamp)") }
                        }
                    }
                } else if store.pending[id] == nil && store.errors[id] == nil {
                    if topic.results.isEmpty { Text("topics.empty").foregroundStyle(.secondary) }
                    else { Text("topics.emptyFiltered").foregroundStyle(.secondary) }
                }
            }
            .safeAreaPadding(.bottom, playerClearance)
            .navigationTitle(topic.name)
            .onChange(of: topic.results.map { $0.id.videoID }, initial: true) { _, ids in
                updateOmissions(ids)
            }
            .onReceive(NotificationCenter.default.publisher(for: .watchHistoryDidChange)) { _ in
                updateOmissions(topic.results.map { $0.id.videoID })
            }
            .onChange(of: topic.id, initial: true) { direction = topic.steering ?? "" }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { renaming = true } label: { Label("topics.rename", systemImage: "pencil") }
                        .accessibilityIdentifier("topic.rename")
                }
            }
            .sheet(isPresented: $arranging, onDismiss: {
                if let pendingQueue {
                    choosing = false
                    picked = []
                    self.pendingQueue = nil
                    pendingQueue.start(in: app)
                }
            }) {
                RecommendationPlaylistEditor(app: app, videos: picked, onSave: { choosing = false; picked = [] }) {
                    pendingQueue = $0
                }
            }
            .sheet(isPresented: $renaming) {
                TopicNameEditor(store: store, topicID: id, name: topic.name) { store.rename(id, to: $0) }
            }
        }
    }

    private func row(_ result: TopicRecommendation) -> some View {
        Button {
            if choosing {
                if let index = picked.firstIndex(where: { $0.id == result.video.id }) { picked.remove(at: index) }
                else { picked.append(result.video) }
            } else {
                app.instancesManager.prepareTopicPlayback(for: result.video)
                app.playerService.openVideo(result.video)
            }
        } label: {
            HStack(spacing: 12) {
                if choosing {
                    Image(systemName: picked.contains(where: { $0.id == result.video.id }) ? "checkmark.circle.fill" : "circle")
                }
                if let url = result.video.reliableThumbnailURL {
                    AsyncImage(url: url) { image in image.resizable().scaledToFill() }
                        placeholder: { Color.secondary.opacity(0.1) }
                        .frame(width: 88, height: 50)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: result.video.title).font(.headline)
                    VideoMetadataLine(video: result.video)
                    if !result.video.author.name.isEmpty {
                        Text(verbatim: result.video.author.name).font(.caption).foregroundStyle(.secondary)
                    }
                    if result.discovery == true { Label("discovery.angle", systemImage: "safari").font(.caption).foregroundStyle(.secondary) }
                    Text(verbatim: result.reason).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("topic.result." + result.video.id.videoID)
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            if app.queueManager.isQueueEnabled {
                Button {
                    app.instancesManager.prepareTopicPlayback(for: result.video)
                    app.queueManager.addToQueue(result.video)
                    app.toastManager.showSuccess(String(localized: "topics.queued"))
                } label: { Label("queue.action.addToQueue", systemImage: "text.append") }
                .tint(.indigo)
                .accessibilityIdentifier("topic.enqueue." + result.video.id.videoID)
            }
        }
    }

    private func updateOmissions(_ ids: [String]) {
        omitted = app.navigationCoordinator.youtubeRecommendations.memory.excludedFromCurrentPage(
            watched: app.dataManager.watchedYouTubeIDs(among: Set(ids)))
        picked.removeAll { omitted.contains($0.id.videoID) }
    }

    private func refresh() async {
        guard !app.settingsManager.incognitoModeEnabled else { return }
        store.steer(direction, for: id)
        await store.refresh(id, in: app, language: locale.identifier)
    }
}

extension TopicRecommendationStore {
    func refresh(_ id: UUID, in app: AppEnvironment, language: String) async {
        await refresh(id) { topic in try await Self.load(topic, in: app, language: language) }
    }

    func refreshHome(in app: AppEnvironment, language: String) async {
        await refreshHome { topic in
            guard !app.settingsManager.incognitoModeEnabled else { throw CancellationError() }
            return try await Self.load(topic, in: app, language: language)
        }
    }

    private static func load(_ topic: RecommendationTopic, in app: AppEnvironment, language: String) async throws -> [TopicRecommendation] {
        let source = app.instancesManager.instance(for: .global(provider: ContentSource.youtubeProvider)) ?? TopicRecommendations.publicInstance
        guard !app.settingsManager.incognitoModeEnabled else { throw CancellationError() }
        let memory = app.navigationCoordinator.youtubeRecommendations.memory
        let useInterests = UserDefaults.standard.object(forKey: "discovery.useInterests") as? Bool ?? true
        let interests = useInterests ? discoveryInterests(app, memory: memory) : []
        let rows = try await TopicRecommendations.load(topic: topic, language: language, interests: interests,
            excluded: memory.suppressed(), enrich: { video in
                guard !app.settingsManager.incognitoModeEnabled else { return nil }
                return try? await app.contentService.video(id: video.id.videoID, instance: source).description
            }, search: { query in
            guard !app.settingsManager.incognitoModeEnabled else { throw CancellationError() }
            let results = try await app.contentService.search(query: query, instance: source).videos
            guard !app.settingsManager.incognitoModeEnabled else { throw CancellationError() }
            let watched = app.dataManager.watchedYouTubeIDs(among: Set(results.map { $0.id.videoID }))
            return results.filter { !watched.contains($0.id.videoID) }
        }, ask: { stage, model, input in
            guard !app.settingsManager.incognitoModeEnabled else { throw CancellationError() }
            return try await TopicRecommendations.ask(stage, model: model, input: input)
        })
        guard !app.settingsManager.incognitoModeEnabled else { throw CancellationError() }
        let excluded = memory.suppressed().union(app.dataManager.watchedYouTubeIDs(among: Set(rows.map { $0.id.videoID })))
        return rows.filter { !excluded.contains($0.id.videoID) }
    }
    /// A bounded sample of affirmative choices. Notes, account IDs and viewing timelines stay local.
    private static func discoveryInterests(_ app: AppEnvironment, memory: DiscoveryMemory) -> [String] {
        var hints = [String]()
        if app.settingsManager.saveWatchHistory {
            let recent = memory.viewing.sorted { $0.updated > $1.updated }
            for v in recent.filter({ ($0.seconds >= 30 && $0.fraction >= 0.5) || $0.seconds >= 600 }).prefix(8) {
                hints.append("Viewed \(Int(v.fraction * 100))% (\(v.seconds / 60) min): \(v.title.prefix(100)) — \(v.channel.prefix(60))")
            }
        }
        let bookmarks = app.dataManager.bookmarks(limit: 60).filter { $0.toVideo().id == .global($0.videoID) }
        for item in bookmarks.sorted(by: { ($0.tagsModifiedAt ?? $0.createdAt) > ($1.tagsModifiedAt ?? $1.createdAt) }).prefix(8) {
            let tags = item.tags.prefix(4).map { String($0.prefix(28)) }.joined(separator: ", ")
            hints.append("Bookmarked: \(item.title.prefix(100)) \(tags.isEmpty ? "" : "Tags: " + tags)")
        }
        for item in (app.downloadManager.activeDownloads + app.downloadManager.completedDownloads)
            .filter({ $0.videoID == .global($0.videoID.videoID) }).prefix(5) {
            hints.append("Selected for offline: \(item.title.prefix(100))")
        }
        if let later = app.dataManager.playlist(forID: DataManager.watchLaterID) {
            for item in later.sortedItems.reversed().filter({ $0.toVideo().id == .global($0.videoID) }).prefix(5) {
                hints.append("Saved for later: \(item.title.prefix(100))")
            }
        }
        return hints
    }
}
#endif
