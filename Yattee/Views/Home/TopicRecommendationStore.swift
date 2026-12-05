//
//  TopicRecommendationStore.swift
//  Yattee
//
//  On-device topics and their most recent successful refresh.
//

import Foundation
import Observation

enum TopicModel: String, CaseIterable, Codable, Sendable {
    case sonnet = "Sonnet"
    case opus = "Opus"

    var apiID: String {
        switch self {
        case .sonnet: SonnetSubtitleTranslation.model
        case .opus: "claude-opus-5-5"
        }
    }
}

struct TopicRecommendation: Codable, Identifiable, Hashable, Sendable {
    let video: Video
    let reason: String
    var discovery: Bool?
    var searchQuery: String?
    var id: VideoID { video.id }
}

struct RecommendationTopic: Codable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var model: TopicModel = .sonnet
    var steering: String?
    var results: [TopicRecommendation] = []
    var refreshedAt: Date?
    var rankedBy: TopicModel?
    enum BuiltIn: String, Codable, Sendable { case talks }
    var builtIn: BuiltIn?
    var isTalks: Bool { builtIn == .talks }
}

@Observable @MainActor
final class TopicRecommendationStore {
    private static let key = "youtube.recommendationTopics.v1"
    private let defaults: UserDefaults
    private(set) var topics: [RecommendationTopic]
    private let talksKey = "discovery.addedTalksTopic.v1"
    private let talksIdentityKey = "discovery.identifiedTalksTopic.v1"
    private(set) var refreshingHome = false
    private(set) var homeRefreshError: String?
    private(set) var pending: [UUID: UUID] = [:]
    private(set) var errors: [UUID: String] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([RecommendationTopic].self, from: $0) }
        if let saved {
            topics = saved
        } else {
            topics = [
                String(localized: "topics.fitness"), String(localized: "topics.startups"),
                String(localized: "topics.maker"), String(localized: "topics.travel"),
                String(localized: "topics.photography")
            ].map { RecommendationTopic(name: $0) }
        }
        if saved == nil || !defaults.bool(forKey: talksIdentityKey) {
            let name = String(localized: "discovery.talks")
            // Original installs stored only the localized title, including after a locale change.
            let shippedNames = [name, "Talks & roundtables", "演讲与圆桌访谈"]
            if let i = topics.firstIndex(where: { shippedNames.contains($0.name) }) {
                topics[i].builtIn = .talks
            } else if saved == nil || !defaults.bool(forKey: talksKey) {
                topics.insert(RecommendationTopic(name: name, steering: String(localized: "discovery.talks.prompt"),
                                                  builtIn: .talks), at: 0)
            }
            save()
            defaults.set(true, forKey: talksKey)
            defaults.set(true, forKey: talksIdentityKey)
        }
    }

    func steer(_ text: String, for id: UUID) {
        guard let index = topics.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        topics[index].steering = trimmed.isEmpty ? nil : String(trimmed.prefix(400))
        save()
    }

    /// Keep the ranking within each topic while avoiding repeated cards across the Home page.
    func homePreviews(excluding watched: Set<String>, topicID: UUID? = nil) -> [(topic: RecommendationTopic, rows: [TopicRecommendation])] {
        var shown = watched
        return topics.filter { topicID == nil || $0.id == topicID }.map { topic in
            var rows: [TopicRecommendation] = []
            for row in topic.results where shown.insert(row.video.id.videoID).inserted {
                rows.append(row)
                if rows.count == 12 { break }
            }
            return (topic, rows)
        }
    }

    /// Interleave topics in rank order and keep the signed-in feed within reach on Home.
    static func mixedHomeRows(_ groups: [[TopicRecommendation]]) -> [TopicRecommendation] {
        var rows: [TopicRecommendation] = []
        for index in 0..<(groups.map(\.count).max() ?? 0) {
            for group in groups where group.indices.contains(index) {
                rows.append(group[index])
                if rows.count == 12 { return rows }
            }
        }
        return rows
    }

    func validName(_ raw: String, editing id: UUID? = nil) -> String? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 80,
              !topics.contains(where: { $0.id != id && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else { return nil }
        return name
    }

    @discardableResult
    func add(_ raw: String) -> UUID? {
        guard let name = validName(raw) else { return nil }
        let topic = RecommendationTopic(name: name)
        topics.append(topic)
        save()
        return topic.id
    }

    func rename(_ id: UUID, to raw: String) {
        guard let name = validName(raw, editing: id), let i = topics.firstIndex(where: { $0.id == id }),
              topics[i].name != name else { return }
        pending[id] = nil
        errors[id] = nil
        topics[i].name = name
        topics[i].builtIn = nil
        topics[i].results = []
        topics[i].refreshedAt = nil
        topics[i].rankedBy = nil
        save()
    }

    func setModel(_ model: TopicModel, for id: UUID) {
        guard let i = topics.firstIndex(where: { $0.id == id }), model != topics[i].model else { return }
        pending[id] = nil
        errors[id] = nil
        topics[i].model = model
        save()
    }

    @discardableResult
    func refresh(_ id: UUID, load: (RecommendationTopic) async throws -> [TopicRecommendation]) async -> TopicRecommendationError? {
        guard pending[id] == nil, let topic = topics.first(where: { $0.id == id }) else { return nil }
        let request = UUID()
        pending[id] = request
        errors[id] = nil
        defer { if pending[id] == request { pending[id] = nil } }
        do {
            let results = try await load(topic)
            try Task.checkCancellation()
            guard pending[id] == request, let i = topics.firstIndex(where: { $0.id == id }) else { return nil }
            guard !results.isEmpty else { throw TopicRecommendationError.noCandidates }
            topics[i].results = results
            topics[i].refreshedAt = Date()
            topics[i].rankedBy = results.allSatisfy { $0.searchQuery == nil } ? topic.model : nil
            save()
        } catch {
            guard pending[id] == request, !Task.isCancelled, !(error is CancellationError) else { return nil }
            let failure = error as? TopicRecommendationError ?? .searchFailed
            errors[id] = failure.localizedDescription
            return failure
        }
        return nil
    }

    func refreshHome(load: (RecommendationTopic) async throws -> [TopicRecommendation]) async {
        guard !refreshingHome else { return }
        refreshingHome = true
        homeRefreshError = nil
        defer { refreshingHome = false }
        let oldest = topics.filter { pending[$0.id] == nil }.sorted {
            ($0.refreshedAt ?? .distantPast) < ($1.refreshedAt ?? .distantPast)
        }
        for topic in oldest.prefix(5) {
            guard !Task.isCancelled else { break }
            if let failure = await refresh(topic.id, load: load) {
                homeRefreshError = topic.name + " · " + failure.localizedDescription
                if failure == .missingKey || failure == .serviceUnavailable { break }
            }
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(topics) { defaults.set(data, forKey: Self.key) }
    }
}
