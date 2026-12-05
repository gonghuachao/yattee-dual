//
//  DiscoveryMemory.swift
//  Yattee
//
//  Local recommendation impressions and unique played intervals.
//
import Foundation
import NaturalLanguage

@MainActor
final class DiscoveryMemory {
    struct Viewing: Codable {
        var title: String
        var channel: String
        var duration: Double
        var ranges: [Range<Int>]
        var updated: Date

        var seconds: Int { ranges.reduce(0) { $0 + $1.count } }
        var fraction: Double { duration > 0 ? min(1, Double(seconds) / duration) : 0 }

        mutating func include(_ interval: Range<Int>) {
            guard !interval.isEmpty else { return }
            var merged = [Range<Int>]()
            for range in (ranges + [interval]).sorted(by: { $0.lowerBound < $1.lowerBound }) {
                if let last = merged.last, range.lowerBound <= last.upperBound {
                    merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
                } else { merged.append(range) }
            }
            ranges = merged
        }
    }
    private struct Saved: Codable {
        var seen = [String: Date]()
        var hidden = Set<String>()
        var views = [String: Viewing]()
    }
    private let defaults: UserDefaults
    private let key = "discovery.memory.v1"
    private var saved: Saved
    private var previous: (id: String, time: Double, wall: Date)?
    private var dirty = false
    private var lastFlush = Date.distantPast

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        saved = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
    }
    func suppressed(at now: Date = .now) -> Set<String> {
        let cutoff = now.addingTimeInterval(-7 * 86400)
        return saved.hidden.union(saved.seen.compactMap { $0.value >= cutoff ? $0.key : nil })
    }
    /// A glimpse affects future batches, never the cards already on screen.
    func excludedFromCurrentPage(watched: Set<String>) -> Set<String> {
        saved.hidden.union(watched)
    }
    var viewing: [Viewing] { Array(saved.views.values) }

    /// Reorder only the incoming page. Every fourth slot keeps YouTube's next
    /// untouched choice, so an unfamiliar subject can still reach the top.
    func order(_ titles: [String], tags: [String], useViewing: Bool) -> [Int] {
        let tokenizer = NLTokenizer(unit: .word)
        func words(_ text: String) -> Set<String> {
            let value = text.lowercased()
            tokenizer.string = value
            var result = Set<String>()
            tokenizer.enumerateTokens(in: value.startIndex..<value.endIndex) { range, _ in
                let word = String(value[range])
                if word.count >= 2 { result.insert(word) }
                return true
            }
            return result
        }
        let stop: Set<String> = ["the","this","that","what","and","from","with","how","you","for","why","your","are","was","not","its","一个","如何","什么","这个"]
        var weights = [String: Int]()
        if useViewing {
            let recent = viewing.sorted { $0.updated > $1.updated }
            for item in recent.filter({ ($0.seconds >= 30 && $0.fraction >= 0.5) || $0.seconds >= 600 }).prefix(12) {
                for word in words(item.title + " " + item.channel).subtracting(stop) { weights[word, default: 0] += 1 }
            }
        }
        for tag in Set(tags) { for word in words(tag).subtracting(stop) { weights[word, default: 0] += 3 } }
        let scores = titles.map { words($0).reduce(0) { $0 + (weights[$1] ?? 0) } }
        var ranked = titles.indices.sorted { scores[$0] == scores[$1] ? $0 < $1 : scores[$0] > scores[$1] }
        var result = [Int]()
        while !ranked.isEmpty {
            let index = result.count % 4 == 3 ? (ranked.min() ?? ranked[0]) : ranked[0]
            result.append(index)
            ranked.removeAll { $0 == index }
        }
        return result
    }

    func glimpse(_ id: String, at now: Date = .now) {
        guard now.timeIntervalSince(saved.seen[id] ?? .distantPast) > 3600 else { return }
        saved.seen[id] = now
        dirty = true
    }
    func setHidden(_ id: String, _ hidden: Bool) {
        if hidden { saved.hidden.insert(id) }
        else { saved.hidden.remove(id); saved.seen.removeValue(forKey: id) }
        dirty = true
        flush()
    }
    func interrupt() { previous = nil }
    func sample(video: Video, time: Double, duration: Double, at now: Date = .now) {
        let id = video.id.videoID
        guard video.id == .global(id), !video.isLive, time.isFinite, duration.isFinite,
              time >= 0, duration > 0, time <= duration + 1 else { interrupt(); return }
        defer { previous = (id, time, now) }
        guard let previous, previous.id == id else { return }
        let elapsed = now.timeIntervalSince(previous.wall)
        let delta = time - previous.time
        guard elapsed >= 0, elapsed <= 12, delta > 0, delta <= elapsed * 4 + 1,
              Int(time) > Int(previous.time) else { return }
        var view = saved.views[id] ?? Viewing(title: video.title, channel: video.author.name,
                                              duration: duration, ranges: [], updated: now)
        view.include(Int(previous.time)..<Int(time))
        view.updated = now
        view.duration = duration
        saved.views[id] = view
        dirty = true
        if now.timeIntervalSince(lastFlush) > 30 { flush(at: now) }
    }
    func flush(at now: Date = .now) {
        guard dirty else { return }
        saved.seen = saved.seen.filter { now.timeIntervalSince($0.value) < 7 * 86400 }
        if saved.views.count > 200 {
            for item in saved.views.sorted(by: { $0.value.updated > $1.value.updated }).dropFirst(200) {
                saved.views.removeValue(forKey: item.key)
            }
        }
        if let data = try? JSONEncoder().encode(saved) {
            defaults.set(data, forKey: key)
            lastFlush = now
            dirty = false
        }
    }
}
