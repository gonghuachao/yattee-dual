//
//  GoogleCaptionWindowTests.swift
//  YatteeTests
//
//  Exercise long-video seeking and disk-backed reopening with the network disabled.
//

import Foundation
import Testing
@testable import Yattee

@Suite struct GoogleCaptionWindowTests {
    private actor Requests {
        var starts: [Int] = []
        var documents: [String] = []
        func translate(_ cues: ArraySlice<BilingualSubtitleDocument.Cue>) -> [BilingualSubtitleDocument.Cue] {
            starts.append(cues.first!.start)
            return cues.map { .init(start: $0.start, end: $0.end, text: "中文 " + $0.text) }
        }
        func record(_ document: String) { documents.append(document) }
    }

    @Test func seekThenReopenWithoutNetwork() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        func stamp(_ t: Int) -> String { String(format: "%02d:%02d:%02d.000", t / 3600, t / 60 % 60, t % 60) }
        let vtt = "WEBVTT\n\n" + (0..<720).map { i in
            "\(stamp(i*5)) --> \(stamp(i*5+5))\nSentence \(i).\n\n"
        }.joined()
        let requests = Requests()
        let first = GoogleCaptionWindow(key: "lecture", cache: GoogleCaptionCache(folder: folder), source: { vtt },
                                        translate: { await requests.translate($0) })
        try await first.prepare(seconds: 0, bilingual: true) { document, _ in
            await requests.record(document)
        }
        let opening = try #require(await requests.documents.first)
        #expect(opening.contains("Sentence 0.") && opening.contains("中文 Sentence 0."))
        #expect(!opening.contains("Sentence 6."), "An untranslated cue escaped the initial six-cue window")
        let earlier = await requests.starts.count
        let beforeSeek = await requests.documents.count
        try await first.prepare(seconds: 1800, bilingual: true) { document, _ in await requests.record(document) }
        #expect(await requests.starts[earlier] == 180000)
        #expect(await requests.documents[beforeSeek].contains("中文 Sentence 360."))
        await first.close()
        let reopened = GoogleCaptionWindow(key: "lecture", cache: GoogleCaptionCache(folder: folder), source: {
            Issue.record("Reopened captions downloaded the source"); throw URLError(.notConnectedToInternet)
        }, translate: { _ in
            Issue.record("Reopened captions requested translation"); throw URLError(.notConnectedToInternet)
        })
        let observed = Requests()
        try await reopened.prepare(seconds: 1800, bilingual: true) { document, _ in await observed.record(document) }
        #expect(await observed.documents.count == 1)
        #expect(await observed.documents.first?.contains("中文 Sentence 360.") == true)
    }
}
