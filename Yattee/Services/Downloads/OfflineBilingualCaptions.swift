//
//  OfflineBilingualCaptions.swift
//  Yattee
//
//  Build a complete timed caption file before marking a bilingual download ready.
//

import Foundation

enum OfflineBilingualCaptions {
    static func document(captions: [Caption], session: URLSession) async throws -> String {
        guard let english = DualSubtitlePreferences.match("en", in: captions) else {
            throw DownloadError.downloadFailed(String(localized: "offline.noEnglish"))
        }
        func read(_ caption: Caption) async throws -> String {
            let raw = try await YouTubeTranslatedCaptions.read(caption.url, session: session)
            return try YouTubeTimedTranscript.webVTT(raw, language: caption.languageCode)
        }
        let original = try await read(english)
        if let chinese = DualSubtitlePreferences.match("zh-Hans", in: captions),
           let subtitle = try? await read(chinese), YouTubeTranslatedCaptions.verified(subtitle, target: "zh-Hans") {
            return try BilingualSubtitleDocument.render(primary: original, secondary: subtitle)
        }
        let cues = GoogleSubtitleTranslation.phrases(original)
        guard !cues.isEmpty else { throw DownloadError.downloadFailed(String(localized: "offline.noEnglish")) }
        var translated: [BilingualSubtitleDocument.Cue] = []
        var start = 0
        while start < cues.count {
            var end = start + 1
            var bytes = cues[start].text.utf8.count
            while end < cues.count, end-start < 32, bytes + cues[end].text.utf8.count <= 4500 {
                bytes += cues[end].text.utf8.count
                end += 1
            }
            translated += try await GoogleSubtitleTranslation.translate(cues[start..<end], session: session)
            start = end
        }
        try Task.checkCancellation()
        return try BilingualSubtitleDocument.render(primary: cues, secondary: translated)
    }
}
