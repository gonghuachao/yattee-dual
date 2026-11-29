//
//  SavedHomeAutoplay.swift
//  Yattee
//
//  Choose only among cards actually captured from YouTube Home.
//

#if os(iOS)
import Foundation
import NaturalLanguage

enum SavedHomeAutoplay {
    static func choose(from shuffledRows: [YouTubeRecommendation], after video: Video,
                       excluding: Set<String>, topics: [RecommendationTopic]) -> YouTubeRecommendation? {
        let candidates = shuffledRows.filter { $0.id != video.id.videoID && !excluding.contains($0.id) }
        let sameTopicIDs = Set(topics.filter { topic in
            topic.results.contains { $0.video.id == video.id }
        }.flatMap { $0.results.map { $0.video.id.videoID } })
        let otherTopics = candidates.filter { !sameTopicIDs.contains($0.id) }
        let pool = otherTopics.isEmpty ? candidates : otherTopics
        let previousWords = words(in: video.title)
        return pool.min { first, second in
            previousWords.intersection(words(in: first.title)).count < previousWords.intersection(words(in: second.title)).count
        }
    }

    private static func words(in title: String) -> Set<String> {
        let tokenizer = NLTokenizer(unit: .word)
        let text = title.lowercased()
        tokenizer.string = text
        return Set(tokenizer.tokens(for: text.startIndex..<text.endIndex).map { String(text[$0]) }.filter { $0.count > 1 })
    }
}
#endif
