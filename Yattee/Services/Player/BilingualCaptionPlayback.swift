//
//  BilingualCaptionPlayback.swift
//  Yattee
//
//  Prepare one styled track per selected pair without delaying video startup.
//

import Foundation

@Observable @MainActor
final class BilingualCaptionPlayback {
    struct Selection: Equatable, Sendable {
        let videoID: String
        let primary: Caption?
        let secondary: Caption
        let source: Caption
    }

    private var selection: Selection?
    private var work: Task<Void, Never>?
    private(set) var prepared: Caption?
    private(set) var message: String?

    func reset() {
        work?.cancel()
        work = nil
        selection = nil
        message = nil
        if let prepared { try? FileManager.default.removeItem(at: prepared.url) }
        prepared = nil
    }

    func rejected(_ url: URL) {
        guard let prepared, prepared.url.standardizedFileURL == url.standardizedFileURL else { return }
        try? FileManager.default.removeItem(at: prepared.url)
        self.prepared = nil
        message = String(localized: "captions.youtube.unavailable")
    }

    func update(_ next: Selection?, onFailure: @escaping @MainActor (String) -> Void, onChange: @escaping @MainActor () -> Void) {
        guard selection != next else { return }
        reset()
        guard let next else { return }
        selection = next
        if next.secondary.isYouTubeTranslation { message = String(localized: "captions.youtube.loading") }
        work = Task {
            do {
                let (content, ext) = try await Self.document(next)
                try Task.checkCancellation()
                guard selection == next else { return }
                let file = FileManager.default.temporaryDirectory
                    .appendingPathComponent("yt-dual-" + UUID().uuidString).appendingPathExtension(ext)
                try content.write(to: file, atomically: true, encoding: .utf8)
                prepared = Caption(label: next.secondary.label, languageCode: next.secondary.languageCode, url: file)
                message = nil
                onChange()
            } catch {
                guard !Task.isCancelled, selection == next else { return }
                if next.secondary.isYouTubeTranslation {
                    if case YouTubeTranslatedCaptions.Failure.limited = error {
                        message = String(localized: "captions.youtube.limited")
                    } else {
                        message = String(localized: "captions.youtube.unavailable")
                    }
                    if let message { onFailure(message) }
                }
            }
        }
    }

    private nonisolated static func document(_ pair: Selection) async throws -> (String, String) {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let secondary: String
        if pair.secondary.isYouTubeTranslation {
            secondary = try await YouTubeTranslatedCaptions.fetch(videoID: pair.videoID, source: pair.source, target: pair.secondary.languageCode)
        } else {
            secondary = try await readCaption(pair.secondary, session: session)
        }
        guard let primary = pair.primary else { return (secondary, "vtt") }
        try Task.checkCancellation()
        let original = try await readCaption(primary, session: session)
        return (try BilingualSubtitleDocument.render(primary: original, secondary: secondary), "ass")
    }

    private nonisolated static func readCaption(_ caption: Caption, session: URLSession) async throws -> String {
        let text = try await YouTubeTranslatedCaptions.read(caption.url.absoluteURL, session: session)
        // Preserve the other formats supported by the native player, including local SRT.
        if YouTubeTimedTranscript.isTranscriptXML(text) {
            return try YouTubeTimedTranscript.webVTT(text, language: caption.languageCode)
        }
        return text
    }

}
