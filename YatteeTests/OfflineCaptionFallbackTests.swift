//
//  OfflineCaptionFallbackTests.swift
//  YatteeTests
//

import Foundation
import Testing
@testable import Yattee

struct OfflineCaptionFallbackTests {
    private let vtt = "WEBVTT\n\n00:00:00.000 --> 00:00:03.000\n你好，世界。\n"

    private func prepare(_ tracks: [Caption], repair: Bool = false) async throws -> OfflineBilingualCaptions.Prepared? {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        return try await OfflineBilingualCaptions.prepare(captions: tracks, session: session, videoID: "fixture",
                                                          useSonnet: false, requireBilingual: repair)
    }

    @Test func emptyOrSyntheticTracksAllowVideoOnly() async throws {
        #expect(try await prepare([]) == nil)
        #expect(try await prepare([.youtubeTranslation(target: "zh-Hans")]) == nil)
    }

    @Test func preservesAvailableLanguageAndPrefersPublishedChinese() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try vtt.write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let otherFile = file.appendingPathExtension("ja")
        let japanese = vtt.replacingOccurrences(of: "你好，世界。", with: "こんにちは。")
        try japanese.write(to: otherFile, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: otherFile) }
        let zh = Caption(label: "Chinese", languageCode: "zh-Hans", url: file)
        let ja = Caption(label: "Japanese", languageCode: "ja", url: otherFile)
        #expect(try await prepare([ja, zh]) == .single(vtt: vtt, language: "zh-Hans"))
        #expect(try await prepare([ja]) == .single(vtt: japanese, language: "ja"))
        await #expect(throws: DownloadError.self) { try await prepare([zh], repair: true) }
        let enFile = file.appendingPathExtension("en")
        try vtt.replacingOccurrences(of: "你好，世界。", with: "Hello, world.").write(to: enFile, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: enFile) }
        let en = Caption(label: "English", languageCode: "en-US", url: enFile)
        guard case let .bilingual(document) = try await prepare([zh, en]) else {
            Issue.record("Expected bilingual subtitles for published English and Chinese")
            return
        }
        #expect(document.contains("Hello, world.") && document.contains("你好，世界。"))
        try "WEBVTT\n".write(to: file, atomically: true, encoding: .utf8)
        #expect(try await prepare([zh, ja]) == .single(vtt: japanese, language: "ja"))
        #expect(try await prepare([zh]) == nil)
        let unavailable = Caption(label: "French", languageCode: "fr", url: file)
        #expect(try await prepare([unavailable, ja]) == .single(vtt: japanese, language: "ja"))
    }

    @Test func cancelledPreparationDoesNotEnqueueWithoutSubtitles() async {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await prepare([])
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
