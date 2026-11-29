//  GoogleSubtitleTranslation.swift
//  Yattee
//
//  Translate public English caption text with Google, retaining its cue times.
import Foundation

enum GoogleSubtitleTranslation {
    typealias Cue = BilingualSubtitleDocument.Cue
    enum Failure: Error { case unavailable, invalidResponse }

    static func phrases(_ original: String) -> [Cue] {
        let cues = BilingualSubtitleDocument.cues(original, wordTiming: true)
        var result: [Cue] = []
        for cue in cues {
            if let last = result.last, cue.start >= last.start, cue.start <= last.end + 35,
               cue.end - last.start <= 620, last.text.count + cue.text.count < 115,
               let ending = last.text.last, !".!?,;:".contains(ending) {
                result[result.count - 1] = Cue(start: last.start, end: max(last.end, cue.end), text: last.text + " " + cue.text)
            } else {
                result.append(cue)
            }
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
}
