//
//  TranscriptExport.swift
//  YouTubeTranscript
//
//  Created by David Sherlock on 2025.
//

import Foundation

// Adapted from ArrayPress Swift YouTube Metadata for the native player.
struct YouTubeTimedTranscript {
    let segments: [TranscriptSegment]

    static func fetch(from url: URL, language: String, session: URLSession, referer: URL) async throws -> String {
        guard url.scheme == "https", ["www.youtube.com", "youtube.com", "m.youtube.com"].contains(url.host),
              url.path == "/api/timedtext" else { throw YouTubeTranslatedCaptions.Failure.unavailable }
        let content = try await YouTubeTranslatedCaptions.read(url, session: session, referer: referer)
        return try webVTT(content, language: language)
    }

    static func isTranscriptXML(_ text: String) -> Bool {
        text.range(of: #"^\s*(?:<\?xml[^?]*\?>\s*)?<transcript(?:\s|>)"#, options: .regularExpression) != nil
    }

    static func webVTT(_ content: String, language: String) throws -> String {
        if content.hasPrefix("WEBVTT") { return content }
        guard isTranscriptXML(content) else { throw YouTubeTranslatedCaptions.Failure.invalidCaption }
        let segments = TranscriptParser.parse(content, language: language)
        guard !segments.isEmpty else { throw YouTubeTranslatedCaptions.Failure.invalidCaption }
        let vtt = YouTubeTimedTranscript(segments: segments).vtt()
        guard vtt.contains("-->") else { throw YouTubeTranslatedCaptions.Failure.invalidCaption }
        return vtt
    }
    func vtt() -> String {
        let cues = clampedCues()
        var out = "WEBVTT\n\n"
        for cue in cues {
            out += "\(Self.timestamp(cue.start, millisSeparator: "."))"
            out += " --> "
            out += "\(Self.timestamp(cue.end, millisSeparator: "."))\n"
            out += "\(Self.escapeVTT(cue.text))\n\n"
        }
        return out
    }

    // MARK: - Cue preparation

    private struct Cue {
        let start: Double
        let end: Double
        let text: String
    }

    /// Segments turned into non-overlapping cues, dropping empty text.
    private func clampedCues() -> [Cue] {
        let usable = segments.filter {
            $0.start.isFinite && $0.duration.isFinite && (0..<2_000_000).contains($0.start) &&
            (0..<2_000_000).contains($0.duration) && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.sorted { $0.start < $1.start }
        return usable.enumerated().map { index, segment in
            var end = segment.start + segment.duration
            if index + 1 < usable.count {
                end = segment.duration == 0 ? usable[index + 1].start : min(end, usable[index + 1].start)
            }
            // Guard against zero/negative-length cues from clamping.
            if end <= segment.start { end = segment.start + 0.001 }
            return Cue(start: segment.start, end: end, text: segment.text)
        }
    }

    // MARK: - Formatting

    /// Formats seconds as `HH:MM:SS,mmm` (SRT) or `HH:MM:SS.mmm` (VTT).
    private static func timestamp(_ seconds: Double, millisSeparator: String) -> String {
        let totalMs = Int((max(0, seconds) * 1000).rounded())
        let ms = totalMs % 1000
        let totalSec = totalMs / 1000
        let h = totalSec / 3600
        let m = (totalSec % 3600) / 60
        let s = totalSec % 60
        return String(format: "%02d:%02d:%02d%@%03d", h, m, s, millisSeparator, ms)
    }

    private static func escapeVTT(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
