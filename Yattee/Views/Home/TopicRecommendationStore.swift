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
    var id: VideoID { video.id }
}

struct RecommendationTopic: Codable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var model: TopicModel = .sonnet
    var results: [TopicRecommendation] = []
    var refreshedAt: Date?
    var rankedBy: TopicModel?
}

@Observable @MainActor
final class TopicRecommendationStore {
    private static let key = "youtube.recommendationTopics.v1"
    private let defaults: UserDefaults
    private(set) var topics: [RecommendationTopic]
    private(set) var pending: [UUID: UUID] = [:]
    private(set) var errors: [UUID: String] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([RecommendationTopic].self, from: data) {
            topics = saved
        } else {
            topics = [
                String(localized: "topics.fitness"), String(localized: "topics.startups"),
                String(localized: "topics.maker"), String(localized: "topics.travel"),
                String(localized: "topics.photography")
            ].map { RecommendationTopic(name: $0) }
        }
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

    func refresh(_ id: UUID, load: (RecommendationTopic) async throws -> [TopicRecommendation]) async {
        guard pending[id] == nil, let topic = topics.first(where: { $0.id == id }) else { return }
        let request = UUID()
        pending[id] = request
        errors[id] = nil
        defer { if pending[id] == request { pending[id] = nil } }
        do {
            let results = try await load(topic)
            try Task.checkCancellation()
            guard pending[id] == request, let i = topics.firstIndex(where: { $0.id == id }) else { return }
            guard !results.isEmpty else { throw TopicRecommendationError.noCandidates }
            topics[i].results = results
            topics[i].refreshedAt = Date()
            topics[i].rankedBy = topic.model
            save()
        } catch {
            if pending[id] == request, !Task.isCancelled {
                errors[id] = (error as? TopicRecommendationError ?? .searchFailed).localizedDescription
            }
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(topics) { defaults.set(data, forKey: Self.key) }
    }
}
