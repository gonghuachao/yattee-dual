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
        message = selection?.secondary.isGoogleTranslation == true ? String(localized: "captions.google.unavailable") : String(localized: "captions.youtube.unavailable")
    }

    func update(_ next: Selection?, onFailure: @escaping @MainActor (String) -> Void, onChange: @escaping @MainActor @Sendable () -> Void) {
        guard selection != next else { return }
        reset()
        guard let next else { return }
        selection = next
        if next.secondary.isGoogleTranslation { message = String(localized: "captions.google.loading") }
        else if next.secondary.isTranslation { message = String(localized: "captions.youtube.loading") }
        work = Task {
            do {
                let (content, ext) = try await Self.document(next) { opening, ext in
                    try await self.install(opening, ext: ext, for: next, onChange: onChange)
                }
                try install(content, ext: ext, for: next, onChange: onChange)
            } catch {
                guard !Task.isCancelled, selection == next else { return }
                if next.secondary.isTranslation {
                    if next.secondary.isGoogleTranslation {
                        message = String(localized: "captions.google.unavailable")
                    } else if case YouTubeTranslatedCaptions.Failure.limited = error {
                        message = String(localized: "captions.youtube.limited")
                    } else {
                        message = String(localized: "captions.youtube.unavailable")
                    }
                    if let message { onFailure(message) }
                }
            }
        }
    }

    private func install(_ content: String, ext: String, for pair: Selection, onChange: @MainActor () -> Void) throws {
        try Task.checkCancellation()
        guard selection == pair else { throw CancellationError() }
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("yt-dual-" + UUID().uuidString).appendingPathExtension(ext)
        try content.write(to: file, atomically: true, encoding: .utf8)
        let previous = prepared
        prepared = Caption(label: pair.secondary.label, languageCode: pair.secondary.languageCode, url: file)
        message = nil
        onChange()
        if let previous { try? FileManager.default.removeItem(at: previous.url) }
    }

    private nonisolated static func document(_ pair: Selection, onOpening: @escaping @Sendable (String, String) async throws -> Void) async throws -> (String, String) {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        if pair.secondary.isGoogleTranslation {
            guard pair.source.pickedFileName == nil, ["http", "https"].contains(pair.source.url.scheme),
                  DualSubtitlePreferences.languageKey(pair.source.languageCode) == "en",
                  DualSubtitlePreferences.languageKey(pair.secondary.languageCode) == "zh-Hans" else { throw GoogleSubtitleTranslation.Failure.unavailable }
            let original = try await readCaption(pair.source, session: session)
            let ext = pair.primary == nil ? "vtt" : "ass"
            let text = try await GoogleSubtitleTranslation.document(original: original, bilingual: pair.primary != nil, session: session) {
                try await onOpening($0, ext)
            }
            return (text, ext)
        }
        let secondary: String
        if pair.secondary.isTranslation {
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
