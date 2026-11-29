//
//  GoogleCaptionWindow.swift
//  Yattee
//
//  Keep translation work close to playback and reuse completed cues after reopening.
//

import CryptoKit
import Foundation

actor GoogleCaptionCache {
    static let shared = GoogleCaptionCache(folder: URL.cachesDirectory.appendingPathComponent("GoogleCaptionWindows-v1"))
    let folder: URL
    init(folder: URL) { self.folder = folder }

    struct Entry: Codable, Sendable {
        var cues: [BilingualSubtitleDocument.Cue]
        var chinese: [Int: String] = [:]
        let created: Date
    }

    func url(_ key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(digest)
    }
    func load(_ key: String) -> Entry? {
        let file = url(key)
        guard let data = try? Data(contentsOf: file), data.count <= 16_000_000,
              let entry = try? JSONDecoder().decode(Entry.self, from: data),
              !entry.cues.isEmpty, entry.created.timeIntervalSinceNow > -30 * 86_400 else { return nil }
        return entry
    }
    func save(_ entry: Entry, key: String) {
        guard !Task.isCancelled else { return }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            var merged = entry
            if let old = load(key), old.created == entry.created {
                merged.chinese.merge(old.chinese) { current, _ in current }
            }
            let data = try JSONEncoder().encode(merged)
            guard data.count <= 16_000_000 else { return }
            try data.write(to: url(key), options: .atomic)
            let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
            let files = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))
            let sizes = try files.map { ($0, try $0.resourceValues(forKeys: keys)) }
            var total = 0
            for (file, info) in sizes.sorted(by: { ($0.1.contentModificationDate ?? .distantPast) > ($1.1.contentModificationDate ?? .distantPast) }) {
                total += info.fileSize ?? 0
                if total > 48_000_000 { try? fm.removeItem(at: file) }
            }
        } catch { /* Playback continues from memory if the disk is unavailable. */ }
    }
}

actor GoogleCaptionWindow {
    typealias Cue = BilingualSubtitleDocument.Cue
    typealias Translate = @Sendable (ArraySlice<Cue>) async throws -> [Cue]
    private let key: String
    private let cache: GoogleCaptionCache?
    private let source: @Sendable () async throws -> String
    private let translate: Translate
    private var entry: GoogleCaptionCache.Entry?
    private var loading: Task<GoogleCaptionCache.Entry, Error>?

    init(key: String, cache: GoogleCaptionCache?, source: @escaping @Sendable () async throws -> String,
         translate: @escaping Translate) {
        self.key = key
        self.cache = cache
        self.source = source
        self.translate = translate
    }
    func close() { loading?.cancel() }

    private func load() async throws {
        if entry != nil { return }
        if loading == nil {
            loading = Task { [cache, key, source] in
                if let cached = await cache?.load(key) { return cached }
                let cues = GoogleSubtitleTranslation.phrases(try await source())
                guard !cues.isEmpty else { throw GoogleSubtitleTranslation.Failure.invalidResponse }
                return .init(cues: cues, created: Date())
            }
        }
        guard let loading else { throw CancellationError() }
        do {
            let loaded = try await loading.value
            if entry == nil { entry = loaded }
        } catch {
            self.loading = nil
            throw error
        }
    }

    func prepare(seconds: Double, bilingual: Bool, publish: @Sendable (String, Range<Double>) async throws -> Void) async throws {
        try await load()
        try Task.checkCancellation()
        guard let initial = entry else { throw CancellationError() }
        let cues = initial.cues
        let t = Int(min(max(seconds, 0), 2_000_000) * 100)
        guard let first = cues.firstIndex(where: { $0.end > t }) else { return }
        let end = cues[first...].firstIndex(where: { $0.start > max(t, cues[first].start) + 18_000 }) ?? cues.count
        let start = max(0, first - 4)
        let span = start..<end
        func document(_ rows: [Int: String]) throws -> String {
            let chinese = span.compactMap { index in rows[index].map { Cue(start: cues[index].start, end: cues[index].end, text: $0) } }
            if bilingual { return try BilingualSubtitleDocument.render(primary: Array(cues[span]), secondary: chinese) }
            return YouTubeTimedTranscript(segments: chinese.map {
                TranscriptSegment(text: $0.text, start: Double($0.start) / 100, duration: Double($0.end - $0.start) / 100, language: "zh-Hans")
            }).vtt()
        }
        func publishAvailable(_ rows: [Int: String]) async throws {
            var lower = first, upper = first
            while lower > start, rows[lower-1] != nil { lower -= 1 }
            while upper+1 < end, rows[upper+1] != nil { upper += 1 }
            let covered = Double(cues[lower].start) / 100 ..< Double(cues[upper].end) / 100
            try await publish(document(rows), covered)
        }
        var shown = initial.chinese[first] != nil
        if shown { try await publishAvailable(initial.chinese) }
        var changed = false
        // The first request starts exactly at the playhead. Backfill the short overlap last.
        for region in [first..<end, start..<first] {
            var i = region.lowerBound
            while i < region.upperBound {
                try Task.checkCancellation()
                if entry?.chinese[i] != nil { i += 1; continue }
                var j = i + 1
                var bytes = cues[i].text.utf8.count
                while j < region.upperBound, j - i < (shown ? 30 : 6), entry?.chinese[j] == nil,
                      bytes + cues[j].text.utf8.count <= 4500 {
                    bytes += cues[j].text.utf8.count
                    j += 1
                }
                let translated = try await translate(cues[i..<j])
                try Task.checkCancellation()
                guard translated.count == j-i else { throw GoogleSubtitleTranslation.Failure.invalidResponse }
                for (index, cue) in zip(i..<j, translated) { entry?.chinese[index] = cue.text }
                guard let updated = entry else { throw CancellationError() }
                await cache?.save(updated, key: key)
                try Task.checkCancellation()
                changed = true
                if !shown {
                    try await publishAvailable(updated.chinese)
                    shown = true
                    changed = false
                }
                i = j
            }
        }
        if changed, let entry { try await publishAvailable(entry.chinese) }
    }
}
