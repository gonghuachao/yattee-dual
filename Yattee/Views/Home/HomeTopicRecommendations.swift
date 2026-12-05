//
//  HomeTopicRecommendations.swift
//  Yattee
//
//  Cached Claude picks on iPad Home, refreshed only on explicit request.
//

#if os(iOS)
import SwiftUI

struct HomeTopicRecommendations: View {
    let app: AppEnvironment
    @State private var excluded = Set<String>()
    @State private var selectedTopic: UUID?
    @State private var hasKey = false
    @State private var enteringKey = false
    @State private var topicAwaitingKey: UUID?
    @State private var keyDraft = ""
    @State private var keyError = false
    @Environment(\.scenePhase) private var phase
    @Environment(\.locale) private var locale

    private var store: TopicRecommendationStore { app.navigationCoordinator.topicRecommendations }

    var body: some View {
        let previews = store.homePreviews(excluding: excluded, topicID: selectedTopic)
        let group = previews.first { $0.topic.id == selectedTopic }
        let rows = group?.rows ?? TopicRecommendationStore.mixedHomeRows(previews.map(\.rows))
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Menu {
                    Button(String(localized: "topics.home.all")) { selectedTopic = nil }
                    ForEach(store.topics) { topic in
                        Button(topic.name) { selectedTopic = topic.id }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(verbatim: group?.topic.name ?? String(localized: "topics.home.title"))
                        Image(systemName: "chevron.down").font(.caption)
                    }
                    .font(.headline)
                    .frame(minHeight: 44)
                }
                Spacer()
                if let group {
                    Button {
                        if hasKey || group.topic.isTalks {
                            Task { await store.refresh(group.topic.id, in: app, language: locale.identifier) }
                        } else {
                            topicAwaitingKey = group.topic.id
                            enteringKey = true
                        }
                    } label: {
                        Text(store.pending[group.topic.id] == nil ? LocalizedStringKey("topics.nextBatch") : LocalizedStringKey("topics.updating"))
                            .frame(minHeight: 44)
                    }
                    .disabled(store.pending[group.topic.id] != nil || store.refreshingHome)
                    .accessibilityIdentifier("home.topics.refresh." + group.topic.id.uuidString)
                } else {
                    Button {
                        if hasKey { Task { await store.refreshHome(in: app, language: locale.identifier) } }
                        else { enteringKey = true }
                    } label: {
                        if store.refreshingHome { Text("topics.updating") }
                        else if hasKey { Text("topics.home.refresh") }
                        else { Label("captions.sonnet.key", systemImage: "key") }
                    }
                    .disabled(store.refreshingHome)
                    .accessibilityIdentifier("home.topics.refresh")
                }
            }
            if keyError { Text("captions.sonnet.keyError").font(.footnote).foregroundStyle(.secondary) }
            if let problem = (group.map { store.errors[$0.topic.id] } ?? store.homeRefreshError) {
                Text(verbatim: problem).font(.footnote).foregroundStyle(.secondary)
            }
            if rows.isEmpty {
                let hadResults = group.map { !$0.topic.results.isEmpty } ?? store.topics.contains { !$0.results.isEmpty }
                Text(hadResults ? LocalizedStringKey("topics.home.emptyFiltered") : LocalizedStringKey("topics.home.empty"))
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: HomeRecommendationCard.columns, alignment: .leading, spacing: 18) {
                    ForEach(rows) { row in
                        Button {
                            app.instancesManager.prepareTopicPlayback(for: row.video)
                            app.playerService.openVideo(row.video)
                        } label: {
                            HomeRecommendationCard(video: row.video)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("home.topics.video." + row.video.id.videoID)
                        .contextMenu {
                            if let topic = previews.first(where: { $0.rows.contains(row) })?.topic {
                                Button(topic.name) { app.navigationCoordinator.router.select(.recommendationTopic(topic.id)) }
                            }
                            if app.queueManager.isQueueEnabled {
                                Button {
                                    app.instancesManager.prepareTopicPlayback(for: row.video)
                                    app.queueManager.addToQueue(row.video)
                                    app.toastManager.showSuccess(String(localized: "topics.queued"))
                                } label: { Label("queue.action.addToQueue", systemImage: "text.append") }
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal).padding(.bottom)
        .onAppear { updateHomeState() }
        .onChange(of: phase) { _, newPhase in
            if newPhase == .active { updateHomeState() }
        }
        .alert(String(localized: "captions.sonnet.key"), isPresented: $enteringKey) {
            SecureField(String(localized: "captions.sonnet.key"), text: $keyDraft).autocorrectionDisabled()
            Button(String(localized: "common.cancel"), role: .cancel) { keyDraft = ""; topicAwaitingKey = nil }
            Button(String(localized: "captions.sonnet.save")) {
                let key = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                keyDraft = ""
                guard !key.isEmpty else { return }
                keyError = SonnetSubtitleTranslation.store.set(key, forKey: SonnetSubtitleTranslation.account, synchronizable: false) != 0
                if !keyError, let topicAwaitingKey {
                    hasKey = true
                    Task { await store.refresh(topicAwaitingKey, in: app, language: locale.identifier) }
                } else if !keyError {
                    hasKey = true
                    Task { await store.refreshHome(in: app, language: locale.identifier) }
                }
                topicAwaitingKey = nil
            }
        }
        .onChange(of: store.topics.flatMap { $0.results.map { $0.video.id.videoID } }) { updateExclusions() }
        .onChange(of: app.navigationCoordinator.isPlayerExpanded) {
            if !app.navigationCoordinator.isPlayerExpanded { updateExclusions() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .watchHistoryDidChange)) { _ in updateExclusions() }
    }

    private func updateExclusions() {
        let ids = Set(store.topics.flatMap { $0.results.map { $0.video.id.videoID } })
        excluded = app.navigationCoordinator.youtubeRecommendations.memory.excludedFromCurrentPage(watched: app.dataManager.watchedYouTubeIDs(among: ids))
    }

    private func updateHomeState() {
        hasKey = SonnetSubtitleTranslation.store.value(forKey: SonnetSubtitleTranslation.account)?.isEmpty == false
        updateExclusions()
    }
}
#endif
