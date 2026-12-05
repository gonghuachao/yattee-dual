//
//  TopicRecommendationTests.swift
//  YatteeTests
//
//  Synthetic search, ranking, cache and queue fixtures. No external services.
//

import Foundation
import Testing
#if os(iOS)
import UIKit
#endif
@testable import Yattee

@Suite("Topic recommendations")
@MainActor
struct TopicRecommendationTests {
    private let first = Video.metadataUnavailable(for: "DemoVideo01", title: "Studio lighting")
    private let second = Video.metadataUnavailable(for: "DemoVideo02", title: "Portrait lighting")

    @Test func mixedHomeRotatesTopicsAndKeepsEachTopicsRankOrder() {
        let groups = (0..<3).map { topic in
            (0..<8).map { index in
                let video = Video.metadataUnavailable(for: String(format: "%011d", topic * 10 + index), title: "Sample")
                return TopicRecommendation(video: video, reason: "")
            }
        }
        let rows = TopicRecommendationStore.mixedHomeRows([groups[0], [], groups[1], groups[2]])
        #expect(rows.map(\.id) == (0..<4).flatMap { index in groups.map { $0[index].id } })
        #expect(TopicRecommendationStore.mixedHomeRows([]).isEmpty)
    }

    @Test func interestMemoryIgnoresSeekAndReplayAndExpiresImpressions() throws {
        let domain = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let memory = DiscoveryMemory(defaults: defaults)
        let now = Date()
        func sample(_ position: Int, _ elapsed: Int) {
            memory.sample(video: first, time: Double(position), duration: 100, at: now.addingTimeInterval(Double(elapsed)))
        }
        sample(0, 0); sample(5, 5); sample(90, 6); sample(95, 11)
        memory.interrupt()
        sample(0, 12); sample(5, 17)
        #expect(memory.viewing.first?.seconds == 10)
        memory.glimpse("shown", at: now)
        memory.setHidden("dismissed", true)
        let reopened = DiscoveryMemory(defaults: defaults)
        #expect(reopened.suppressed(at: now) == ["shown", "dismissed"])
        #expect(reopened.suppressed(at: now.addingTimeInterval(8 * 86400)) == ["dismissed"])
        reopened.setHidden("dismissed", false)
        #expect(!reopened.suppressed().contains("dismissed"))
        let titles = ["Travel", "Birds", "Cities", "Optics", "Optics rig", "Camera optics"]
        #expect(memory.order(titles, tags: ["optics"], useViewing: false) == [3,4,5,0,1,2])
    }

    @Test func reservesPlacesForTwoAdjacentAnglesAndHonorsExclusions() async throws {
        var topic = RecommendationTopic(name: "Engineering")
        topic.steering = "first-hand accounts"
        let ids = (0..<16).map { String(format: "candidate%02d", $0) }
        let rows = try await TopicRecommendations.load(topic: topic, language: "zh", interests: ["Tagged: optics"],
            excluded: [ids[0]], search: { query in
                let start = Int(query)! * 3
                return ids[start...min(start + 3, 15)].map { Video.metadataUnavailable(for: $0, title: $0) }
            }, ask: { stage, _, input in
                #expect(input.steering == "first-hand accounts")
                #expect(input.interests == ["Tagged: optics"])
                if case .plan = stage { return Data(#"{"queries":["0","1","2","3","4"]}"#.utf8) }
                let candidates = try #require(input.candidates)
                #expect(!candidates.contains { $0.id == ids[0] })
                return try JSONSerialization.data(withJSONObject: ["choices": candidates.map { ["id": $0.id, "reason": "Specific case"] }])
            })
        #expect(rows.count == 12)
        #expect(rows.filter { ids[10...].contains($0.id.videoID) }.count >= 2)
    }

    @Test func refreshOnlyRanksFreshCandidates() async throws {
        var topic = RecommendationTopic(name: "Photography")
        topic.results = [.init(video: first, reason: "previous")]
        let rows = try await TopicRecommendations.load(topic: topic, language: "en", search: { _ in [first, second] }, ask: { stage, _, input in
            switch stage {
            case .plan:
                #expect(input.previousTitles == [first.title])
                return Data(#"{"queries":["street portraits"]}"#.utf8)
            case .rank:
                #expect(input.candidates?.map(\.id) == [second.id.videoID])
                return Data(#"{"choices":[{"id":"DemoVideo02","reason":"Street portraits"}]}"#.utf8)
            }
        })
        #expect(rows.map(\.video) == [second])
    }

    @Test func executesPlannedSearchesAndRanksOnlyReturnedIDs() async throws {
        var searched: [String] = []
        var modelIDs: [String] = []
        let topic = RecommendationTopic(name: "portrait photography", model: .opus)
        let results = try await TopicRecommendations.load(topic: topic, language: "zh-Hans", search: { query in
            searched.append(query)
            if query == "lens practice" { throw TopicRecommendationError.searchFailed }
            return [first, second, first, Video.metadataPlaceholder(for: "invalid")]
        }, ask: { stage, model, input in
            modelIDs.append(model.apiID)
            #expect(input.topic == topic.name)
            #expect(input.language == "zh-Hans")
            switch stage {
            case .plan:
                #expect(input.candidates == nil)
                return Data(#"{"queries":["lens practice"," studio lighting ","studio lighting",""]}"#.utf8)
            case .rank:
                #expect(input.candidates?.map(\.id) == [first.id.videoID, second.id.videoID])
                return Data(#"{"choices":[{"id":"DemoVideo02","reason":"演示人像布光"},{"id":"Invented099","reason":"invented"},{"id":"DemoVideo02","reason":"repeat"},{"id":"DemoVideo01","reason":"演示影棚布光"}]}"#.utf8)
            }
        })
        #expect(searched == ["lens practice", "studio lighting"])
        #expect(modelIDs == ["claude-opus-5-5", "claude-opus-5-5"])
        #expect(results.map(\.video) == [second, first])
        #expect(results.first?.reason == "演示人像布光")
    }

    @Test func talksWithoutAKeyInterleavesGroundedResultsAndHonorsExclusions() async throws {
        var topic = RecommendationTopic(name: "Talks", builtIn: .talks)
        topic.results = [.init(video: first, reason: "prior")]
        let hidden = "TalkVideo99"
        var queries = [String]()
        let rows = try await TopicRecommendations.load(topic: topic, language: "zh", excluded: [hidden], search: { query in
            queries.append(query)
            if queries.count == 3 { throw TopicRecommendationError.searchFailed }
            let numbered = (0..<8).map { i in
                Video.metadataUnavailable(for: String(format: "TalkVideo%02d", queries.count * 10 + i), title: query)
            }
            return [first, second, second, .metadataUnavailable(for: hidden, title: "hidden"), .metadataPlaceholder(for: "invalid")] + numbered
        }, ask: { _, _, _ in throw TopicRecommendationError.missingKey })

        #expect(queries.contains("一席 演讲"))
        #expect(queries.contains("TED Talks"))
        #expect(rows.count == 12)
        #expect(Set(rows.map(\.id)).count == rows.count)
        #expect(!rows.contains { [hidden, first.id.videoID, "invalid"].contains($0.id.videoID) })
        #expect(rows[0].video == second)
        #expect(rows[1...3].map(\.searchQuery) == [queries[0], queries[1], queries[3]])
    }

    @Test func talksRecoversFromMalformedRankingButRespectsCancellation() async throws {
        let topic = RecommendationTopic(name: "Talks", builtIn: .talks)
        let rows = try await TopicRecommendations.load(topic: topic, language: "en", search: { _ in [first] },
            ask: { stage, _, _ in
                if case .plan = stage { return Data(#"{"queries":["planned"]}"#.utf8) }
                return Data(#"{"choices":[{"id":"Invented099","reason":"invented"}]}"#.utf8)
            })
        #expect(rows.map(\.video) == [first])
        #expect(rows.first?.searchQuery != nil)

        var calls = 0
        await #expect(throws: CancellationError.self) {
            try await TopicRecommendations.load(topic: topic, language: "en", search: { _ in
                calls += 1
                throw CancellationError()
            }, ask: { _, _, _ in throw TopicRecommendationError.serviceUnavailable })
        }
        #expect(calls == 1)
        await #expect(throws: TopicRecommendationError.missingKey) {
            try await TopicRecommendations.load(topic: RecommendationTopic(name: "Birding"), language: "en",
                search: { _ in Issue.record("Unexpected search"); return [] },
                ask: { _, _, _ in throw TopicRecommendationError.missingKey })
        }
    }

    @Test func legacyChineseTalksKeepsItsIDAndCachedSearchSurvivesAnEmptyRefresh() async throws {
        let suite = "LegacyTalks." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var legacy = RecommendationTopic(name: "演讲与圆桌访谈")
        legacy.results = [.init(video: first, reason: "original")]
        legacy.rankedBy = .opus
        defaults.set(try JSONEncoder().encode([legacy]), forKey: "youtube.recommendationTopics.v1")
        defaults.set(true, forKey: "discovery.addedTalksTopic.v1")

        let store = TopicRecommendationStore(defaults: defaults)
        let migrated = try #require(store.topics.first)
        #expect(store.topics.count == 1)
        #expect(migrated.isTalks && migrated.id == legacy.id)
        #expect(migrated.results == legacy.results && migrated.rankedBy == .opus)
        for _ in 0..<2 {
            await store.refresh(legacy.id) { topic in
                try await TopicRecommendations.load(topic: topic, language: "en", search: { _ in [second] },
                    ask: { _, _, _ in throw TopicRecommendationError.missingKey })
            }
        }
        let reopened = TopicRecommendationStore(defaults: defaults)
        let saved = try #require(reopened.topics.first)
        #expect(saved.id == legacy.id && saved.isTalks)
        #expect(saved.results.map(\.video) == [second])
        #expect(saved.results.first?.searchQuery != nil && saved.rankedBy == nil)
        #expect(store.errors[legacy.id] == TopicRecommendationError.noCandidates.localizedDescription)
        reopened.rename(legacy.id, to: "Gardening")
        let hasBuiltInTalks = TopicRecommendationStore(defaults: defaults).topics.contains(where: \.isTalks)
        #expect(!hasBuiltInTalks)
    }

    @Test func preservesLastSuccessAfterFailureAndIgnoresObsoleteResponse() async throws {
        let suite = "TopicRecommendationTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = TopicRecommendationStore(defaults: defaults)
        let id = try #require(store.add(" Night photography "))
        let otherID = try #require(store.add("Drawing"))
        #expect(store.add("NIGHT PHOTOGRAPHY") == nil)
        store.setModel(.opus, for: id)
        let rows = [TopicRecommendation(video: second, reason: "Field tutorial"),
                    TopicRecommendation(video: first, reason: "Studio tutorial")]
        await store.refresh(id) { _ in rows }
        await store.refresh(id) { _ in throw TopicRecommendationError.serviceUnavailable }
        #expect(store.errors[id] != nil)
        #expect(store.pending[id] == nil)
        let reopened = TopicRecommendationStore(defaults: defaults)
        let saved = try #require(reopened.topics.first { $0.id == id })
        #expect(saved.name == "Night photography")
        #expect(saved.model == .opus)
        #expect(saved.rankedBy == .opus)
        #expect(saved.results == rows)
        #expect(saved.refreshedAt != nil)
        #expect(reopened.topics.first { $0.id == otherID }?.results.isEmpty == true)
        // Simulate editing the topic during an outstanding search.
        await reopened.refresh(id) { _ in
            reopened.rename(id, to: "Film photography")
            return rows
        }
        let renamed = try #require(TopicRecommendationStore(defaults: defaults).topics.first { $0.id == id })
        #expect(renamed.name == "Film photography")
        #expect(renamed.results.isEmpty)
        #expect(renamed.refreshedAt == nil)
    }

    @Test func manualHomeRefreshFillsFiveTopicsAndKeepsTalksOnUpgrade() async throws {
        let suite = "TopicHome." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = TopicRecommendationStore(defaults: defaults)
        store.add("Gardening")
        #expect(store.topics.first?.steering != nil)
        var calls = 0
        await store.refreshHome { _ in
            calls += 1
            let extra = (1...14).map { Video.metadataPlaceholder(for: "topic-\(calls)-\($0)") }
            return ([first, second] + extra).map { TopicRecommendation(video: $0, reason: "fixture") }
        }
        #expect(calls == 5)
        let reopened = TopicRecommendationStore(defaults: defaults)
        #expect(reopened.topics.map(\.id) == store.topics.map(\.id))
        let preview = reopened.homePreviews(excluding: [first.id.videoID])
        #expect(preview.count == 7)
        let ids = preview.flatMap { $0.rows.map { $0.video.id.videoID } }
        #expect(preview.filter { !$0.rows.isEmpty }.allSatisfy { $0.rows.count == 12 })
        #expect(Set(ids).count == 60)
        #expect(!ids.contains(first.id.videoID))
        #expect(ids.first == second.id.videoID)
        calls = 0
        await reopened.refreshHome { _ in calls += 1; throw TopicRecommendationError.missingKey }
        #expect(calls == 1)
        #expect(reopened.homeRefreshError != nil)
    }

    @Test func customizedRecentSectionPersistsAcrossSettingsInstances() throws {
        let suite = "HomeVisibility." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsManager(defaults: defaults)
        settings.setHomeSection(.history, visible: true)
        settings.setHomeSection(.continueWatching, visible: true)
        settings.setHomeSection(.history, visible: false)
        let reopened = SettingsManager(defaults: defaults)
        #expect(!reopened.visibleSections().contains(.history))
        #expect(reopened.visibleSections().contains(.continueWatching))
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .pad {
            #expect(!reopened.visibleShortcuts().contains(.history))
            reopened.setHomeShortcut(.continueWatching, visible: false)
            #expect(!SettingsManager(defaults: defaults).visibleSections().contains(.continueWatching))
        }
        #endif
    }

    #if os(iOS)
    @Test func existingHiddenHistoryShortcutSuppressesLegacyShelfOnlyOnce() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return }
        let suite = "Home311." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(try JSONEncoder().encode([HomeShortcutItem.history: false]), forKey: "iOS.homeShortcutVisibility")
        defaults.set(try JSONEncoder().encode([HomeSectionItem.history: true, .continueWatching: true]), forKey: "iOS.homeSectionVisibility")
        let migrated = SettingsManager(defaults: defaults)
        #expect(!migrated.visibleSections().contains(.history))
        #expect(migrated.visibleSections().contains(.continueWatching))
        migrated.setHomeSection(.history, visible: true)
        let reopened = SettingsManager(defaults: defaults)
        #expect(reopened.visibleSections().contains(.history))
        #expect(!reopened.visibleShortcuts().contains(.history))
    }

    @Test func genuineFeedFallbackPrefersAnotherTopicAndYieldsToLateQueueItems() throws {
        let suite = "HomeAutoplay." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let different = YouTubeRecommendation(id: "DemoVideo03", title: "Traditional bread baking")
        let same = YouTubeRecommendation(id: second.id.videoID, title: second.title)
        var topic = RecommendationTopic(name: "lighting")
        topic.results = [first, second].map { TopicRecommendation(video: $0, reason: "fixture") }
        #expect(SavedHomeAutoplay.choose(from: [same, different], after: first, excluding: [], topics: [topic]) == different)
        #expect(SavedHomeAutoplay.choose(from: [], after: first, excluding: [], topics: [topic]) == nil)
        #expect(SavedHomeAutoplay.choose(from: [same, different], after: first, excluding: [same.id, different.id], topics: [topic]) == nil)
        guard UIDevice.current.userInterfaceIdiom == .pad else { return }
        let nav = NavigationCoordinator(defaults: defaults)
        let feed = try JSONEncoder().encode([different])
        #expect(nav.youtubeRecommendations.replace(with: feed, fromSafari: true))
        nav.isPlayerExpanded = true
        let client = HTTPClient()
        let service = PlayerService(httpClient: client, contentService: ContentService(httpClient: client),
                                    dataManager: try DataManager(inMemory: true))
        service.setNavigationCoordinator(nav)
        let previousMode = service.state.queueMode
        defer { service.state.queueMode = previousMode }
        service.state.queueMode = .normal
        service.state.setCurrentVideo(first, stream: nil)
        let settings = SettingsManager(defaults: defaults)
        settings.queueAutoPlayNext = false
        service.setSettingsManager(settings)
        #expect(service.state.hasNext)
        let preview = service.nextAutoplayVideo
        #expect(preview?.video.id.videoID == different.id)
        #expect(service.nextAutoplayVideo?.id == preview?.id)
        service.backendDidFinishPlaying(MPVBackend())
        #expect(service.nextAutoplayVideo?.video.id.videoID == different.id)
        #expect(service.state.queue.isEmpty)
        service.state.addToQueue(second)
        #expect(service.nextAutoplayVideo?.video == second)
        service.state.clearQueue()
        nav.youtubeRecommendations.clear()
        #expect(service.nextAutoplayVideo == nil)
    }

    @Test func temporarySourceAndQueueAppendPreserveActivePlayback() throws {
        let suite = "TopicQueueTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let instances = InstancesManager(defaults: defaults)
        instances.prepareTopicPlayback(for: first)
        #expect(instances.instance(for: first) == TopicRecommendations.publicInstance)
        #expect(instances.instance(for: second) == nil)
        #expect(instances.instances.isEmpty)

        let state = PlayerState()
        let queue = QueueManager(contentService: ContentService(httpClient: HTTPClient()))
        queue.setPlayerState(state)
        let current = Video.metadataPlaceholder(for: "Playing0001")
        state.setCurrentVideo(current, stream: nil)
        state.setPlaybackState(.playing)
        state.currentTime = 42
        queue.addToQueue(second)
        let previousID = try #require(state.queue.first?.id)
        queue.addToQueue(first)
        #expect(state.queue.map(\.video) == [second, first])
        #expect(state.queue.first?.id == previousID)
        state.moveQueueItems(fromOffsets: IndexSet(integer: 1), toOffset: 0)
        #expect(state.queue.map(\.video) == [first, second])
        #expect(state.currentVideo == current)
        #expect(state.playbackState == .playing)
        #expect(state.currentTime == 42)
    }
    #endif
}
