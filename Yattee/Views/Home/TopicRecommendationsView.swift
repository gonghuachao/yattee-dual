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
    @Environment(\.locale) private var locale
    @Environment(\.miniPlayerBottomClearance) private var playerClearance

    private var store: TopicRecommendationStore { app.navigationCoordinator.topicRecommendations }
    private var instance: Instance {
        app.instancesManager.instance(for: .global(provider: ContentSource.youtubeProvider)) ?? TopicRecommendations.publicInstance
    }

    var body: some View {
        if let topic = store.topics.first(where: { $0.id == id }) {
            List {
                Section {
                    Picker("topics.model", selection: Binding(get: { topic.model }, set: { store.setModel($0, for: id) })) {
                        ForEach(TopicModel.allCases, id: \.self) { model in Text(verbatim: model.rawValue).tag(model) }
                    }
                    .accessibilityIdentifier("topic.model")
                    Button {
                        Task { await refresh() }
                    } label: {
                        HStack {
                            Label("topics.refresh", systemImage: "arrow.clockwise")
                            if store.pending[id] != nil { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(store.pending[id] != nil)
                    .accessibilityIdentifier("topic.refresh")
                } footer: {
                    Text("topics.source \(instance.displayName)")
                }
                if let error = store.errors[id] {
                    Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
                }
                if !topic.results.isEmpty {
                    Section {
                        ForEach(topic.results) { result in
                            row(result)
                        }
                    } header: {
                        if let date = topic.refreshedAt, let model = topic.rankedBy {
                            Text("topics.ranked \(model.rawValue) \(date.formatted(date: .abbreviated, time: .shortened))")
                        }
                    }
                } else if store.pending[id] == nil && store.errors[id] == nil {
                    Text("topics.empty").foregroundStyle(.secondary)
                }
            }
            .safeAreaPadding(.bottom, playerClearance)
            .navigationTitle(topic.name)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { renaming = true } label: { Label("topics.rename", systemImage: "pencil") }
                        .accessibilityIdentifier("topic.rename")
                }
            }
            .sheet(isPresented: $renaming) {
                TopicNameEditor(store: store, topicID: id, name: topic.name) { store.rename(id, to: $0) }
            }
        }
    }

    private func row(_ result: TopicRecommendation) -> some View {
        Button {
            app.instancesManager.prepareTopicPlayback(for: result.video)
            app.playerService.openVideo(result.video)
        } label: {
            HStack(spacing: 12) {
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

    private func refresh() async {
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
        return try await TopicRecommendations.load(topic: topic, language: language, search: { query in
            try await app.contentService.search(query: query, instance: source).videos
        }, ask: TopicRecommendations.ask)
    }
}
#endif
