//
//  BilingualCaptionPlayback.swift
//  Yattee
//
//  Prepare a styled subtitle track for the selected pair and playback position.
//

import Foundation

@Observable @MainActor
final class BilingualCaptionPlayback {
    struct Selection: Equatable, Sendable {
        let videoID: String
        let primary: Caption?
        let secondary: Caption
        let source: Caption
        let hasGoogleFallback: Bool
    }

    private let cache: GoogleCaptionCache
    typealias ReadSource = @Sendable (Caption, URLSession) async throws -> String
    typealias TranslatePaid = @Sendable (ArraySlice<BilingualSubtitleDocument.Cue>, CaptionTranslationModel, URLSession) async throws -> [BilingualSubtitleDocument.Cue]
    typealias Sleep = @Sendable (TimeInterval) async throws -> Void
    private let sleep: Sleep
    private let readSource: ReadSource
    private let translatePaid: TranslatePaid
    init(cache: GoogleCaptionCache = .shared,
         sleep: @escaping Sleep = { try await Task.sleep(for: .seconds($0)) },
         readSource: @escaping ReadSource = { try await BilingualCaptionPlayback.readCaption($0, session: $1) },
         translatePaid: @escaping TranslatePaid = { try await SonnetSubtitleTranslation.translate($0, model: $1, session: $2) }) {
        self.sleep = sleep
        self.cache = cache
        self.readSource = readSource
        self.translatePaid = translatePaid
    }

    @ObservationIgnored private var canvasWidth = BilingualSubtitleDocument.defaultWidth
    @ObservationIgnored private var background = BilingualSubtitleBackground.perLine
    @ObservationIgnored private var restyling: Task<Void, Never>?
    @ObservationIgnored private var selection: Selection?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var google: GoogleCaptionWindow?
    @ObservationIgnored private var cacheAllowed = true
    @ObservationIgnored private var covered: Range<Double>?
    @ObservationIgnored private var anchor: TimeInterval?
    @ObservationIgnored private var nextPaidRefresh = -Double.infinity
    @ObservationIgnored private var previousTime: TimeInterval?
    @ObservationIgnored private var change: (@MainActor @Sendable () -> Void)?
    @ObservationIgnored private var failure: (@MainActor (String) -> Void)?
    @ObservationIgnored private var retryAfter: Date?
    private(set) var original: Caption?
    var meteredTrackAtPlayhead: Caption? {
        guard let previousTime, covered?.contains(previousTime) == true else { return nil }
        return prepared
    }
    var canRetryMetered: Bool { failed && google != nil && selection?.secondary.claudeModel != nil }
    private(set) var failed = false
    private(set) var prepared: Caption?
    private(set) var message: String?

    func reset() {
        restyling?.cancel()
        restyling = nil
        work?.cancel()
        work = nil
        if let google { Task { await google.close() } }
        google = nil
        covered = nil
        anchor = nil
        nextPaidRefresh = -.infinity
        previousTime = nil
        retryAfter = nil
        change = nil
        failure = nil
        selection = nil
        failed = false
        message = nil
        if let prepared { try? FileManager.default.removeItem(at: prepared.url) }
        prepared = nil
        if let original { try? FileManager.default.removeItem(at: original.url) }
        original = nil
    }

    func rejected(_ url: URL) {
        guard let prepared, prepared.url.standardizedFileURL == url.standardizedFileURL else { return }
        try? FileManager.default.removeItem(at: prepared.url)
        self.prepared = nil
        failed = true
        if let model = selection?.secondary.claudeModel { message = model.unavailable; return }
        message = selection?.secondary.isGoogleTranslation == true ? String(localized: "captions.google.unavailable") : String(localized: "captions.youtube.unavailable")
    }

    func update(_ next: Selection?, position: TimeInterval = 0, isPlaying: Bool = true, cacheAllowed: Bool = true, background: BilingualSubtitleBackground = .perLine, canvasWidth: Int = BilingualSubtitleDocument.defaultWidth, onFailure: @escaping @MainActor (String) -> Void, onChange: @escaping @MainActor @Sendable () -> Void) {
        let layoutChanged = self.background != background || self.canvasWidth != canvasWidth
        self.canvasWidth = canvasWidth
        self.background = background
        guard selection != next || self.cacheAllowed != cacheAllowed else {
            if layoutChanged, let next, let file = prepared?.url, file.pathExtension == "ass" {
                restyling?.cancel()
                restyling = Task {
                    guard let content = try? String(contentsOf: file, encoding: .utf8) else { return }
                    try? await install(content, coverage: covered, ext: "ass", for: next, renderedAs: nil, replacing: file, onChange: onChange)
                }
            }
            return
        }
        reset()
        guard let next else { return }
        selection = next
        self.cacheAllowed = cacheAllowed
        if next.secondary.isGoogleTranslation || next.secondary.claudeModel != nil {
            let model = next.secondary.claudeModel
            guard next.source.pickedFileName == nil, ["http", "https"].contains(next.source.url.scheme),
                  DualSubtitlePreferences.languageKey(next.source.languageCode) == "en",
                  DualSubtitlePreferences.languageKey(next.secondary.languageCode) == "zh-Hans" else {
                failed = true
                message = model?.unavailable ?? String(localized: "captions.google.unavailable")
                if let message { onFailure(message) }
                return
            }
            message = model.map { String(format: String(localized: "captions.claude.loading"), $0.name) } ?? String(localized: "captions.google.loading")
            let session = URLSession(configuration: .ephemeral)
            let key = model?.cacheKey(videoID: next.videoID, source: next.source, target: next.secondary.languageCode)
                ?? ["google-phrases-v2", next.videoID, next.source.languageCode, next.source.label, next.secondary.languageCode].joined(separator: "\n")
            let readSource = self.readSource
            let translatePaid = self.translatePaid
            google = GoogleCaptionWindow(key: key, cache: cacheAllowed ? cache : nil, source: {
                try await readSource(next.source, session)
            }, translate: { batch in
                if let model { return try await translatePaid(batch, model, session) }
                return try await GoogleSubtitleTranslation.translate(batch, session: session)
            })
            change = onChange
            failure = onFailure
            follow(position, isPlaying: isPlaying)
            return
        }
        if next.secondary.isTranslation { message = String(localized: "captions.youtube.loading") }
        work = Task {
            do {
                let (content, ext) = try await Self.document(next, background: background)
                try await install(content, ext: ext, for: next, renderedAs: background, onChange: onChange)
            } catch {
                guard !Task.isCancelled, selection == next else { return }
                failed = true
                if next.secondary.isTranslation {
                    if case YouTubeTranslatedCaptions.Failure.limited = error {
                        message = String(localized: "captions.youtube.limited")
                    } else {
                        message = String(localized: "captions.youtube.unavailable")
                    }
                    if let message { onFailure(message) }
                }
                if selection == next { onChange() }
            }
        }
    }

    func pauseMeteredWork() {
        guard selection?.secondary.claudeModel != nil else { return }
        work?.cancel()
        self.work = nil
        nextPaidRefresh = -.infinity
        if !failed { message = nil }
    }

    func retryMetered(isPlaying: Bool) {
        guard canRetryMetered else { return }
        failed = false
        message = nil
        nextPaidRefresh = -.infinity
        follow(previousTime ?? 0, isPlaying: isPlaying)
    }

    func follow(_ seconds: TimeInterval, isPlaying: Bool = true, seeking: Bool = false) {
        guard seconds.isFinite, seconds >= 0, let google, let selection, let change else { return }
        let paid = selection.secondary.claudeModel != nil
        if paid, !isPlaying, !seeking { return }
        let jumped = (paid && seeking) || (previousTime.map { abs(seconds - $0) > 5 } ?? false)
        let wasShowingMetered = meteredTrackAtPlayhead != nil
        previousTime = seconds
        if paid {
            if jumped { pauseMeteredWork() }
            if wasShowingMetered != (meteredTrackAtPlayhead != nil) { change() }
            guard !failed, isPlaying, work == nil, jumped || seconds >= nextPaidRefresh else { return }
        } else {
            if jumped, let covered, covered.contains(seconds), covered.upperBound - seconds > 30 { return }
            if let anchor, !jumped, seconds >= anchor - 2, seconds < anchor + 110 {
                guard let retryAfter, retryAfter <= Date() else { return }
            }
        }
        let opening = anchor == nil || jumped || covered?.contains(seconds) != true
        anchor = seconds
        retryAfter = nil
        work?.cancel()
        let background = self.background
        work = Task {
            defer { if paid, !Task.isCancelled { work = nil } }
            do {
                let publish: @Sendable (String, Range<Double>) async throws -> Void = { document, covered in
                    try await self.install(document, coverage: covered, ext: selection.primary == nil ? "vtt" : "ass", for: selection, renderedAs: background, onChange: change)
                }
                if let model = selection.secondary.claudeModel {
                    try await prepareMetered(google, selection: selection, model: model, seconds: seconds,
                                             opening: opening, background: background, publish: publish)
                } else {
                    try await google.prepare(seconds: seconds, bilingual: selection.primary != nil, background: background, publish: publish)
                }
            } catch {
                guard !Task.isCancelled, self.selection == selection,
                      !(error is CancellationError), (error as? URLError)?.code != .cancelled else { return }
                if !paid { retryAfter = Date().addingTimeInterval(30) }
                let notice = selection.secondary.claudeModel?.failureMessage(for: error) ?? String(localized: "captions.google.unavailable")
                let notify = message != notice
                failed = true
                message = notice
                if notify { failure?(notice) }
                if self.selection == selection { change() }
            }
        }
    }

    private func prepareMetered(_ window: GoogleCaptionWindow, selection: Selection, model: CaptionTranslationModel,
                                seconds: Double, opening: Bool, background: BilingualSubtitleBackground,
                                publish: @Sendable (String, Range<Double>) async throws -> Void) async throws {
        var attempt = 0
        while true {
            try Task.checkCancellation()
            do {
                if original == nil, selection.primary == selection.source {
                    let text = try await window.primaryWebVTT()
                    try Task.checkCancellation()
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent("yt-dual-" + UUID().uuidString + ".vtt")
                    try text.write(to: url, atomically: true, encoding: .utf8)
                    original = Caption(label: selection.source.label, languageCode: selection.source.languageCode, url: url)
                    change?()
                }
                let refresh = try await window.prepareMetered(seconds: previousTime ?? seconds, opening: opening,
                    bilingual: selection.primary != nil, background: background, publish: publish)
                try Task.checkCancellation()
                nextPaidRefresh = refresh
                message = nil
                return
            } catch {
                try Task.checkCancellation()
                attempt += 1
                guard let delay = SonnetSubtitleTranslation.retryDelay(for: error, attempt: attempt) else { throw error }
                message = String(format: String(localized: "captions.claude.retrying"), model.name, attempt)
                try await sleep(delay)
            }
        }
    }

    private func install(_ content: String, coverage: Range<Double>? = nil, ext: String, for pair: Selection,
                         renderedAs: BilingualSubtitleBackground?, replacing: URL? = nil, onChange: @MainActor () -> Void) async throws {
        var document = content
        var renderedAs = renderedAs
        var renderedWidth = BilingualSubtitleDocument.defaultWidth
        while ext == "ass", renderedAs != background || renderedWidth != canvasWidth {
            try Task.checkCancellation()
            let target = background
            let width = canvasWidth
            document = await Task.detached {
                BilingualSubtitleDocument.restyled(content, background: target, canvasWidth: width) ?? content
            }.value
            renderedAs = target
            renderedWidth = width
        }
        try Task.checkCancellation()
        guard selection == pair, replacing == nil || prepared?.url == replacing else { throw CancellationError() }
        if replacing != nil, document == content { return }
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("yt-dual-" + UUID().uuidString).appendingPathExtension(ext)
        try document.write(to: file, atomically: true, encoding: .utf8)
        if replacing == nil {
            failed = false
            if pair.secondary.claudeModel == nil { message = nil }
        }
        covered = coverage
        let previous = prepared
        prepared = Caption(label: pair.secondary.label, languageCode: pair.secondary.languageCode, url: file)
        onChange()
        if let previous { try? FileManager.default.removeItem(at: previous.url) }
    }

    private nonisolated static func document(_ pair: Selection, background: BilingualSubtitleBackground) async throws -> (String, String) {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        func secondaryText() async throws -> String {
            guard pair.secondary.isTranslation else { return try await readCaption(pair.secondary, session: session) }
            func fetch() async throws -> String {
                try await YouTubeTranslatedCaptions.fetch(videoID: pair.videoID, source: pair.source, target: pair.secondary.languageCode)
            }
            guard pair.hasGoogleFallback else { return try await fetch() }
            // Leave time in the opening budget for Google if the automatic YouTube request stalls.
            return try await withThrowingTaskGroup(of: String.self) { group in
                group.addTask { try await fetch() }
                group.addTask {
                    try await Task.sleep(for: .seconds(3))
                    throw YouTubeTranslatedCaptions.Failure.unavailable
                }
                defer { group.cancelAll() }
                guard let value = try await group.next() else { throw CancellationError() }
                return value
            }
        }
        async let secondary = secondaryText()
        guard let primary = pair.primary else { return (try await secondary, "vtt") }
        let original = try await readCaption(primary, session: session)
        let translated = try await secondary
        try Task.checkCancellation()
        let content = try BilingualSubtitleDocument.render(primary: BilingualSubtitleDocument.cues(original),
                                                         secondary: BilingualSubtitleDocument.cues(translated), pairedOnly: true, background: background)
        return (content, "ass")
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
