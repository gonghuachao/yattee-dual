//  GoogleSubtitleTranslation.swift
//  Yattee
//
//  Translate public English caption text with Google, retaining its cue times.
import Foundation

enum GoogleSubtitleTranslation {
    typealias Cue = BilingualSubtitleDocument.Cue
    enum Failure: Error { case unavailable, invalidResponse }

    static func phrases(_ original: String) -> [Cue] {
        let cues = BilingualSubtitleDocument.cues(original, freshRollingLines: true)
        var result: [Cue] = []
        var previousText = ""
        for cue in cues {
            if let last = result.last, cue.start >= last.start, cue.start <= last.end + 12 {
                if cue.text == previousText {
                    result[result.count - 1] = Cue(start: last.start, end: max(last.end, cue.end), text: last.text)
                    continue
                }
                if cue.end - last.start <= 650, last.text.count + cue.text.count < 180,
                   !last.text.hasSuffix("."), !last.text.hasSuffix("?"), !last.text.hasSuffix("!") {
                    result[result.count - 1] = Cue(start: last.start, end: max(last.end, cue.end), text: last.text + " " + cue.text)
                    previousText = cue.text
                    continue
                }
            }
            result.append(cue)
            previousText = cue.text
        }
        return result
    }

    static func translate(_ cues: ArraySlice<Cue>, session: URLSession) async throws -> [Cue] {
        try Task.checkCancellation()
        let endpoint = URL(string: "https://translate.googleapis.com/translate_a/t?client=gtx&sl=en&tl=zh-CN")!
        var request = URLRequest(url: endpoint, timeoutInterval: 14)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let fields = try cues.map { cue in
            guard let value = cue.text.addingPercentEncoding(withAllowedCharacters: allowed) else { throw Failure.invalidResponse }
            return "q=" + value
        }
        request.httpBody = Data(fields.joined(separator: "&").utf8)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, data.count <= 1_000_000 else { throw Failure.unavailable }
        let translations = try JSONDecoder().decode([String].self, from: data)
        guard translations.count == cues.count, translations.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { throw Failure.invalidResponse }
        return zip(cues, translations).map { Cue(start: $0.0.start, end: $0.0.end, text: $0.1) }
    }

    static func document(original: String, bilingual: Bool, session: URLSession,
                         onOpening: @Sendable (String) async throws -> Void) async throws -> String {
        let phrases = phrases(original)
        guard !phrases.isEmpty else { throw Failure.invalidResponse }
        var translated: [Cue] = []
        func render() throws -> String {
            if bilingual { return try BilingualSubtitleDocument.render(primary: phrases, secondary: translated) }
            let segments = translated.map { TranscriptSegment(text: $0.text, start: Double($0.start) / 100,
                duration: Double($0.end - $0.start) / 100, language: "zh-Hans") }
            return YouTubeTimedTranscript(segments: segments).vtt()
        }
        while translated.count < phrases.count {
            let start = translated.count
            let maxCues = start == 0 ? 6 : 32
            var end = start
            var length = 0
            while end < phrases.count, end - start < maxCues {
                let nextSize = phrases[end].text.utf8.count
                if end > start && length + nextSize > 4500 { break }
                length += nextSize
                end += 1
            }
            translated += try await translate(phrases[start..<end], session: session)
            try Task.checkCancellation()
            if start == 0 && end < phrases.count { try await onOpening(render()) }
        }
        return try render()
    }
}
