//
//  OfflineBilingualCaptions.swift
//  Yattee
//
//  Build a complete timed caption file before marking a bilingual download ready.
//

import Foundation

enum OfflineBilingualCaptions {
    static func document(captions: [Caption], session: URLSession, videoID: String, useSonnet: Bool, background: BilingualSubtitleBackground = .perLine) async throws -> String {
        guard let english = DualSubtitlePreferences.match("en", in: captions) else {
            throw DownloadError.downloadFailed(String(localized: "offline.noEnglish"))
        }
        func read(_ caption: Caption) async throws -> String {
            let raw = try await YouTubeTranslatedCaptions.read(caption.url, session: session)
            return try YouTubeTimedTranscript.webVTT(raw, language: caption.languageCode)
        }
        let original = try await read(english)
        if !useSonnet, let chinese = DualSubtitlePreferences.match("zh-Hans", in: captions),
           let subtitle = try? await read(chinese), YouTubeTranslatedCaptions.verified(subtitle, target: "zh-Hans") {
            return try BilingualSubtitleDocument.render(primary: original, secondary: subtitle, background: background)
        }
        if !useSonnet, let chinese = try? await YouTubeTranslatedCaptions.fetch(videoID: videoID, source: english, target: "zh-Hans") {
            return try BilingualSubtitleDocument.render(primary: original, secondary: chinese, background: background)
        }
        try Task.checkCancellation()
        let cues = GoogleSubtitleTranslation.phrases(original)
        guard !cues.isEmpty else { throw DownloadError.downloadFailed(String(localized: "offline.noEnglish")) }
        let translated = try await translateBatches(cues) { batch in
            if useSonnet { return try await SonnetSubtitleTranslation.translate(batch, session: session) }
            return try await GoogleSubtitleTranslation.translate(batch, session: session)
        }
        return try BilingualSubtitleDocument.render(primary: cues, secondary: translated, background: background)
    }

    static func translateBatches(
        _ cues: [BilingualSubtitleDocument.Cue],
        translate: @escaping GoogleCaptionWindow.Translate
    ) async throws -> [BilingualSubtitleDocument.Cue] {
        var batches: [Range<Int>] = []
        var start = 0
        while start < cues.count {
            var end = start + 1
            var bytes = cues[start].text.utf8.count
            while end < cues.count, end - start < 32, bytes + cues[end].text.utf8.count <= 4500 {
                bytes += cues[end].text.utf8.count
                end += 1
            }
            batches.append(start..<end)
            start = end
        }
        return try await withThrowingTaskGroup(of: (Int, [BilingualSubtitleDocument.Cue]).self) { group in
            var results = Array(repeating: [BilingualSubtitleDocument.Cue](), count: batches.count)
            for (index, range) in batches.enumerated() {
                try Task.checkCancellation()
                if index >= 2, let (finished, translated) = try await group.next() {
                    results[finished] = translated
                }
                group.addTask { (index, try await translate(cues[range])) }
            }
            for try await (finished, translated) in group {
                results[finished] = translated
            }
            return results.flatMap { $0 }
        }
    }
}
