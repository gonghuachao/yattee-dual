//
//  OfflineBilingualCaptions.swift
//  Yattee
//
//  Build a complete timed caption file before marking a bilingual download ready.
//

import Foundation

enum OfflineBilingualCaptions {
    enum Prepared: Equatable, Sendable {
        case bilingual(String)
        case single(vtt: String, language: String)
    }

    static func prepare(captions: [Caption], session: URLSession, videoID: String, useSonnet: Bool,
                        model: CaptionTranslationModel = .sonnet, cache: GoogleCaptionCache? = .shared,
                        background: BilingualSubtitleBackground = .perLine, requireBilingual: Bool = false) async throws -> Prepared? {
        try Task.checkCancellation()
        let published = captions.filter { !$0.isTranslation }
        let english = DualSubtitlePreferences.match("en", in: published)
        let chinese = DualSubtitlePreferences.match("zh-Hans", in: published)
        // Only a subtitle-only repair requires a complete bilingual file.
        if requireBilingual && english == nil {
            throw DownloadError.downloadFailed(String(localized: "offline.noEnglish"))
        }

        let candidates = [english, chinese].compactMap { $0 } + published
        var attempted = Set<URL>()
        for caption in candidates where attempted.insert(caption.url).inserted {
            try Task.checkCancellation()
            let original: String
            do {
                original = try await read(caption, session: session)
            } catch {
                try propagateCancellation(error)
                if requireBilingual { throw error }
                continue
            }

            if caption == english {
                do {
                    let document = try await bilingual(original: original, english: caption, chinese: chinese,
                                                       session: session, videoID: videoID, model: useSonnet ? model : nil, cache: cache, background: background)
                    try Task.checkCancellation()
                    return .bilingual(document)
                } catch {
                    try propagateCancellation(error)
                    if requireBilingual { throw error }
                }
            }
            return .single(vtt: original, language: caption.languageCode)
        }
        return nil
    }

    private static func propagateCancellation(_ error: Error) throws {
        try Task.checkCancellation()
        if error is CancellationError || (error as? URLError)?.code == .cancelled { throw error }
    }

    private static func read(_ caption: Caption, session: URLSession) async throws -> String {
        let raw = try await YouTubeTranslatedCaptions.read(caption.url, session: session)
        try Task.checkCancellation()
        let vtt = try YouTubeTimedTranscript.webVTT(raw, language: caption.languageCode)
        guard !BilingualSubtitleDocument.cues(vtt).isEmpty else { throw YouTubeTranslatedCaptions.Failure.invalidCaption }
        return vtt
    }

    private static func bilingual(original: String, english: Caption, chinese: Caption?, session: URLSession, videoID: String,
                                  model: CaptionTranslationModel?, cache: GoogleCaptionCache?, background: BilingualSubtitleBackground) async throws -> String {
        if model == nil, let chinese,
           let subtitle = try? await read(chinese, session: session), YouTubeTranslatedCaptions.verified(subtitle, target: "zh-Hans") {
            return try BilingualSubtitleDocument.render(primary: original, secondary: subtitle, background: background)
        }
        if model == nil, let chinese = try? await YouTubeTranslatedCaptions.fetch(videoID: videoID, source: english, target: "zh-Hans") {
            return try BilingualSubtitleDocument.render(primary: original, secondary: chinese, background: background)
        }
        try Task.checkCancellation()
        let cues = GoogleSubtitleTranslation.phrases(original)
        guard !cues.isEmpty else { throw DownloadError.downloadFailed(String(localized: "offline.noEnglish")) }
        let translated: [BilingualSubtitleDocument.Cue]
        if let model {
            let key = model.cacheKey(videoID: videoID, source: english, target: "zh-Hans")
            let window = GoogleCaptionWindow(key: key, cache: cache, source: { original }, translate: { batch in
                try await SonnetSubtitleTranslation.translate(batch, model: model, session: session)
            })
            translated = try await window.complete(cues: cues)
        } else {
            translated = try await translateBatches(cues) { batch in
                try await GoogleSubtitleTranslation.translate(batch, session: session)
            }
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
