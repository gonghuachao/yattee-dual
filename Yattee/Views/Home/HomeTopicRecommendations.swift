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
    @State private var watched = Set<String>()
    @State private var hasKey = false
    @State private var enteringKey = false
    @State private var topicAwaitingKey: UUID?
    @State private var keyDraft = ""
    @State private var keyError = false
    @Environment(\.scenePhase) private var phase
    @Environment(\.locale) private var locale

    private var store: TopicRecommendationStore { app.navigationCoordinator.topicRecommendations }

    var body: some View {
        let previews = store.homePreviews(excluding: watched)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("topics.home.title").font(.headline)
                Spacer()
                if store.refreshingHome { ProgressView().controlSize(.small) }
                Button {
                    if hasKey { Task { await store.refreshHome(in: app, language: locale.identifier) } }
                    else { enteringKey = true }
                } label: {
                    if hasKey { Label("topics.home.refresh", systemImage: "arrow.clockwise") }
                    else { Label("captions.sonnet.key", systemImage: "key") }
                }
                .disabled(store.refreshingHome)
                .accessibilityIdentifier("home.topics.refresh")
            }
            if previews.allSatisfy({ $0.rows.isEmpty }) {
                if store.topics.contains(where: { !$0.results.isEmpty }) {
                    Text("topics.home.emptyFiltered").font(.subheadline).foregroundStyle(.secondary)
                } else {
                    Text("topics.home.empty").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            if keyError {
                Text("captions.sonnet.keyError").font(.footnote).foregroundStyle(.secondary)
            }
            if let problem = store.homeRefreshError {
                Text(verbatim: problem).font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(previews, id: \.topic.id) { group in
                HStack {
                    Button {
                        app.navigationCoordinator.router.select(.recommendationTopic(group.topic.id))
                    } label: {
                        Label(group.topic.name, systemImage: "slider.horizontal.3").font(.subheadline.bold())
                    }
                    Spacer()
                    if store.pending[group.topic.id] != nil { ProgressView().controlSize(.small) }
                    Button {
                        if hasKey {
                            Task { await store.refresh(group.topic.id, in: app, language: locale.identifier) }
                        } else {
                            topicAwaitingKey = group.topic.id
                            enteringKey = true
                        }
                    } label: { Label("topics.nextBatch", systemImage: "arrow.clockwise") }
                    .disabled(store.pending[group.topic.id] != nil || store.refreshingHome)
                    .accessibilityIdentifier("home.topics.refresh." + group.topic.id.uuidString)
                }
                if let error = store.errors[group.topic.id] {
                    Text(verbatim: error).font(.footnote).foregroundStyle(.secondary)
                }
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(group.rows) { row in
                            Button {
                                app.instancesManager.prepareTopicPlayback(for: row.video)
                                app.playerService.openVideo(row.video)
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    AsyncImage(url: row.video.reliableThumbnailURL) { image in
                                        image.resizable().scaledToFill()
                                    } placeholder: { Rectangle().fill(.quaternary) }
                                    .frame(width: 176, height: 99)
                                    .clipShape(RoundedRectangle(cornerRadius: 7))
                                    if row.discovery == true { Label("discovery.angle", systemImage: "safari").font(.caption).foregroundStyle(.secondary) }
                                    Text(verbatim: row.video.title).font(.subheadline.bold()).lineLimit(2)
                                    VideoMetadataLine(video: row.video)
                                    Text(verbatim: row.reason).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                }
                                .frame(width: 176, alignment: .leading)
                                .multilineTextAlignment(.leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("home.topics.video." + row.video.id.videoID)
                            .contextMenu {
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
                .scrollIndicators(.hidden)
            }
        }
        .padding(.horizontal).padding(.bottom)
        .onAppear { loadOnFirstVisit() }
        .onChange(of: phase) { _, newPhase in
            if newPhase == .active { loadOnFirstVisit() }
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
        .onChange(of: store.topics.flatMap { $0.results.map { $0.video.id.videoID } }, initial: true) { _, ids in
            watched = app.dataManager.watchedYouTubeIDs(among: Set(ids))
        }
        .onReceive(NotificationCenter.default.publisher(for: .watchHistoryDidChange)) { _ in
            watched = app.dataManager.watchedYouTubeIDs(among: Set(store.topics.flatMap { $0.results.map { $0.video.id.videoID } }))
        }
    }
    private func loadOnFirstVisit() {
        hasKey = SonnetSubtitleTranslation.store.value(forKey: SonnetSubtitleTranslation.account)?.isEmpty == false

    }
}
#endif
