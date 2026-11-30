//
//  MeteredCaptionWindowTests.swift
//  YatteeTests
//
//  Check paid playback demand and reuse without sending requests to Anthropic.
//

import Foundation
import Testing
@testable import Yattee

@Suite struct MeteredCaptionWindowTests {
    private typealias Cue = BilingualSubtitleDocument.Cue
    private static let source = Caption.preview
    private static let vtt = YouTubeTimedTranscript(segments: (0..<120).map {
        TranscriptSegment(text: "Sentence \($0).", start: Double($0 * 5), duration: 5, language: "en")
    }).vtt()

    private actor Requests {
        var batches: [[Int]] = []
        var cancelled: [Int] = []
        func translate(_ cues: ArraySlice<Cue>, stallAt: Set<Int> = []) async throws -> [Cue] {
            let times = cues.map(\.start)
            batches.append(times)
            if let start = times.first, stallAt.contains(start) {
                do { try await Task.sleep(for: .seconds(30)) }
                catch { cancelled.append(start); throw error }
            }
            return cues.map { Cue(start: $0.start, end: $0.end, text: "中文 " + $0.text) }
        }
    }

    @MainActor private func until(_ condition: () async -> Bool) async throws {
        let timeout = ContinuousClock.now.advanced(by: .seconds(5))
        while !(await condition()) {
            guard ContinuousClock.now < timeout else { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test @MainActor func paidPlaybackRefillsOnProgressAndFreezesWhilePaused() async throws {
        let requests = Requests()
        let playback = BilingualCaptionPlayback(readSource: { _, _ in Self.vtt }, translatePaid: { cues, model, _ in
            #expect(model == .haiku)
            return try await requests.translate(cues)
        })
        defer { playback.reset() }
        let pair = BilingualCaptionPlayback.Selection(videoID: "lecture", primary: nil,
            secondary: .claudeTranslation(target: "zh-Hans", model: .haiku), source: Self.source, hasGoogleFallback: false)
        playback.update(pair, isPlaying: false, cacheAllowed: false, onFailure: { Issue.record("\($0)") }, onChange: {})
        #expect(await requests.batches.isEmpty)
        playback.follow(0)
        try await until { playback.prepared != nil }
        #expect(await requests.batches == [[0, 500, 1000, 1500]])
        for second in 1...11 { playback.follow(Double(second)) }
        playback.follow(12, isPlaying: false)
        playback.follow(13, isPlaying: false)
        #expect(await requests.batches.count == 1)
        playback.follow(13)
        try await until {
            guard let file = playback.prepared?.url, let content = try? String(contentsOf: file, encoding: .utf8) else { return false }
            return content.contains("中文 Sentence 8.")
        }
        #expect(await requests.batches == [[0, 500, 1000, 1500], [2000, 2500, 3000, 3500, 4000]])
    }

    @Test @MainActor func pausedSeekAndExitCancelStaleRequests() async throws {
        let requests = Requests()
        let playback = BilingualCaptionPlayback(readSource: { _, _ in Self.vtt }, translatePaid: { cues, _, _ in
            try await requests.translate(cues, stallAt: [0, 30000])
        })
        defer { playback.reset() }
        let pair = BilingualCaptionPlayback.Selection(videoID: "lecture", primary: nil,
            secondary: .claudeTranslation(target: "zh-Hans", model: .sonnet), source: Self.source, hasGoogleFallback: false)
        playback.update(pair, cacheAllowed: false, onFailure: { Issue.record("\($0)") }, onChange: {})
        try await until { await requests.batches.count == 1 }
        playback.follow(300, isPlaying: false, seeking: true)
        try await until { await requests.cancelled == [0] }
        #expect(await requests.batches.count == 1)
        playback.follow(300)
        try await until { await requests.batches.count == 2 }
        #expect(await requests.batches.last?.first == 30000)
        playback.reset()
        try await until { await requests.cancelled == [0, 30000] }
        #expect(playback.prepared == nil)
    }

    @Test func reopeningAndDownloadingReuseOnlyMatchingModelRows() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = GoogleCaptionCache(folder: directory)
        let requests = Requests()
        func window(_ model: CaptionTranslationModel) -> GoogleCaptionWindow {
            GoogleCaptionWindow(key: model.cacheKey(videoID: "lecture", source: Self.source, target: "zh-Hans"),
                                cache: cache, source: { Self.vtt }, translate: { try await requests.translate($0) })
        }
        let sonnet = window(.sonnet)
        let refresh = try await sonnet.prepareMetered(seconds: 300, opening: true, bilingual: false, background: .perLine) { _, _ in }
        #expect(refresh == 312)
        let first = await requests.batches
        #expect(first == [[30000, 30500, 31000, 31500]])
        let reopened = window(.sonnet)
        _ = try await reopened.prepareMetered(seconds: 300, opening: true, bilingual: false, background: .perLine) { doc, _ in
            #expect(doc.contains("中文 Sentence 60."))
        }
        #expect(await requests.batches == first)
        _ = try await window(.haiku).prepareMetered(seconds: 300, opening: true, bilingual: false, background: .perLine) { _, _ in }
        #expect(await requests.batches == first + first)
        let cues = GoogleSubtitleTranslation.phrases(Self.vtt)
        let complete = try await reopened.complete(cues: cues)
        #expect(complete.count == cues.count)
        #expect(complete.last?.text == "中文 Sentence 119.")
        let downloadRequests = await requests.batches.dropFirst(2).flatMap { $0 }
        #expect(downloadRequests.count == cues.count - 4)
        #expect(Set(downloadRequests).isDisjoint(with: Set(first[0])))
        let count = await requests.batches.count
        _ = try await window(.sonnet).complete(cues: cues)
        #expect(await requests.batches.count == count)
    }

    @Test func upgradedPreferencesRetainSonnet() throws {
        let json = #"{"enabled":true,"primaryLanguage":"en","secondaryLanguage":"zh-Hans","useSonnet":true}"#
        var settings = try JSONDecoder().decode(DualSubtitlePreferences.self, from: Data(json.utf8))
        #expect(settings.useSonnet == true && settings.claudeModel == .sonnet)
        settings.claudeModel = .haiku
        let saved = try JSONDecoder().decode(DualSubtitlePreferences.self, from: JSONEncoder().encode(settings))
        #expect(saved.claudeModel == .haiku && saved.useSonnet == true)
        #expect(Caption.claudeTranslation(target: "zh-Hans", model: .haiku).claudeModel == .haiku)
    }
}
