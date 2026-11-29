//
//  TopicRecommendationTests.swift
//  YatteeTests
//
//  Synthetic search, ranking, cache and queue fixtures. No external services.
//

import Foundation
import Testing
@testable import Yattee

@Suite("Topic recommendations")
@MainActor
struct TopicRecommendationTests {
    private let first = Video.metadataUnavailable(for: "DemoVideo01", title: "Studio lighting")
    private let second = Video.metadataUnavailable(for: "DemoVideo02", title: "Portrait lighting")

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

    #if os(iOS)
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
