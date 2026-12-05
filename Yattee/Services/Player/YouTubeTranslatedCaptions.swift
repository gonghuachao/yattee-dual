//
//  YouTubeTranslatedCaptions.swift
//  Yattee
//
//  Obtain the translation advertised by YouTube's own player for a public video.
//

import Foundation

enum YouTubeTranslatedCaptions {
    enum Failure: Error { case unavailable, limited, temporarilyUnavailable, invalidCaption }

    private struct PlayerResponse: Decodable {
        struct Captions: Decodable {
            struct Tracks: Decodable {
                struct Track: Decodable {
                    let baseUrl: String
                    let languageCode: String
                    let isTranslatable: Bool?
                    let kind: String?
                }
                struct Language: Decodable { let languageCode: String }
                let captionTracks: [Track]
                let translationLanguages: [Language]?
            }
            let playerCaptionsTracklistRenderer: Tracks
        }
        let captions: Captions?
    }

    static func translationURL(html: String, source: String, target: String) throws -> URL {
        // Decode just the bootstrap JSON object, respecting braces in JSON strings.
        guard let assignment = html.range(of: #"\bytInitialPlayerResponse\s*=\s*\{"#, options: .regularExpression) else {
            throw Failure.unavailable
        }
        let start = html.index(before: assignment.upperBound)
        var depth = 0, quoted = false, escaped = false
        var end = start
        for index in html[start...].indices {
            let c = html[index]
            if escaped { escaped = false; continue }
            if quoted && c == "\\" { escaped = true; continue }
            if c == "\"" { quoted.toggle(); continue }
            guard !quoted else { continue }
            if c == "{" { depth += 1 }
            if c == "}" {
                depth -= 1
                if depth == 0 { end = html.index(after: index); break }
            }
        }
        let response = try JSONDecoder().decode(PlayerResponse.self, from: Data(html[start..<end].utf8))
        guard let tracks = response.captions?.playerCaptionsTracklistRenderer else { throw Failure.unavailable }
        let targetKey = DualSubtitlePreferences.languageKey(target)
        let published = tracks.captionTracks.filter { DualSubtitlePreferences.languageKey($0.languageCode) == targetKey }
        let track: PlayerResponse.Captions.Tracks.Track
        var translation: String?
        if let match = published.first(where: { $0.kind != "asr" }) ?? published.first {
            track = match
        } else {
            let candidates = tracks.captionTracks.filter {
                $0.isTranslatable == true && DualSubtitlePreferences.languageKey($0.languageCode) == DualSubtitlePreferences.languageKey(source)
            }
            guard let language = tracks.translationLanguages?.first(where: { DualSubtitlePreferences.languageKey($0.languageCode) == targetKey }),
                  let match = candidates.first(where: { $0.kind != "asr" }) ?? candidates.first else { throw Failure.unavailable }
            translation = language.languageCode
            track = match
        }
        guard var parts = URLComponents(string: track.baseUrl),
              parts.scheme == "https", ["www.youtube.com", "youtube.com", "m.youtube.com"].contains(parts.host),
              parts.path == "/api/timedtext", parts.user == nil, parts.password == nil, parts.port == nil else {
            throw Failure.unavailable
        }
        // Keep the server-issued query byte-for-byte, including signed values.
        var query = (parts.percentEncodedQuery ?? "").split(separator: "&").map(String.init)
        query.removeAll { ["tlang", "fmt"].contains(String($0.prefix { $0 != "=" })) }
        if let translation {
            var item = URLComponents()
            item.queryItems = [URLQueryItem(name: "tlang", value: translation)]
            guard let encoded = item.percentEncodedQuery else { throw Failure.unavailable }
            query.append(encoded)
        }
        let format = parts.queryItems?.first { $0.name == "fmt" }?.value
        query.append(targetKey.hasPrefix("zh") && format == "srv1" ? "fmt=srv1" : "fmt=vtt")
        parts.percentEncodedQuery = query.joined(separator: "&")
        guard let url = parts.url else { throw Failure.unavailable }
        return url
    }

    static func verified(_ text: String, target: String) -> Bool {
        guard text.hasPrefix("WEBVTT"), text.contains("-->") else { return false }
        let header = text.components(separatedBy: .newlines).prefix(while: { !$0.isEmpty })
        let declared = header.first(where: { $0.lowercased().hasPrefix("language:") })
            .map { String($0.dropFirst("language:".count)).trimmingCharacters(in: .whitespaces) }
        let targetKey = DualSubtitlePreferences.languageKey(target)
        if targetKey.hasPrefix("zh") {
            if let declared, declared.hasPrefix("zh"), DualSubtitlePreferences.languageKey(declared) != targetKey { return false }
            let sample = BilingualSubtitleDocument.cues(text).prefix(64)
            let chinese = sample.filter { $0.text.range(of: #"[\p{Han}]"#, options: .regularExpression) != nil }.count
            return chinese > 0 && chinese * 2 >= sample.count
        }
        return declared.map { DualSubtitlePreferences.languageKey($0) == targetKey } == true
    }

    static func fetch(videoID: String, source: Caption, target: String) async throws -> String {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let watch = URL(string: "https://www.youtube.com/watch?app=desktop&v=" + videoID)!
        if var parts = URLComponents(url: source.url.absoluteURL, resolvingAgainstBaseURL: false),
           (parts.path.contains("/api/v1/captions/") || parts.path.hasSuffix("/api/timedtext")), ["https", "http"].contains(parts.scheme) {
            var items = parts.queryItems ?? []
            items.removeAll { $0.name == "tlang" }
            items.append(.init(name: "tlang", value: target))
            parts.queryItems = items
            if let url = parts.url {
                do {
                    let result = try await read(url, session: session)
                    if let vtt = try? YouTubeTimedTranscript.webVTT(result, language: target), verified(vtt, target: target) { return vtt }
                } catch Failure.limited { throw Failure.limited }
                catch { try Task.checkCancellation() }
            }
        }
        try Task.checkCancellation()
        let html = try await read(watch, session: session)
        let url = try translationURL(html: html, source: source.languageCode, target: target)
        let vtt = try await YouTubeTimedTranscript.fetch(from: url, language: target, session: session, referer: watch)
        // The direct URL comes from YouTube's translatable track list and the selected target.
        guard verified(vtt, target: target) else { throw Failure.invalidCaption }
        return vtt
    }

    static func read(_ url: URL, session: URLSession, referer: URL? = nil) async throws -> String {
        if url.isFileURL { return try String(contentsOf: url, encoding: .utf8) }
        var request = URLRequest(url: url, timeoutInterval: 14)
        if let referer { request.setValue(referer.absoluteString, forHTTPHeaderField: "Referer") }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw Failure.unavailable }
        if http.statusCode == 429 { throw Failure.limited }
        if [408, 500, 502, 503, 504].contains(http.statusCode) { throw Failure.temporarilyUnavailable }
        guard (200..<300).contains(http.statusCode), data.count <= 12_000_000,
              let string = String(data: data, encoding: .utf8) else { throw Failure.unavailable }
        return string
    }
}
