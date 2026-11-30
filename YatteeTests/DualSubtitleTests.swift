//
//  DualSubtitleTests.swift
//  Yattee
//
//  Covers backend caption parsing, preferences, and the actual libmpv subtitle slots.
//

import Foundation
import Testing
#if os(iOS)
import SwiftUI
#endif
@testable import Yattee

@Suite("Dual subtitles")
struct DualSubtitleTests {
    private func caption(_ code: String, _ label: String) -> Caption {
        Caption(label: label, languageCode: code, url: URL(string: "https://example.org/\(code).vtt")!)
    }

    @MainActor @Test func fillCropsSourceBeforeDrawingSubtitles() {
        let wide = MPVBackend.croppedSize(width: 2560, height: 1080, visible: CGSize(width: 0.5625, height: 1))
        #expect(wide.width == 1440 && wide.height == 1080)
        let tall = MPVBackend.croppedSize(width: 1080, height: 1920, visible: CGSize(width: 1, height: 0.5))
        #expect(tall.width == 1080 && tall.height == 960)
        let fit = MPVBackend.croppedSize(width: 1920, height: 1080, visible: CGSize(width: 1, height: 1))
        #expect(fit.width == 1920 && fit.height == 1080)
    }

    @Test func preferredTracks() {
        let english = caption("en-US", "English")
        let simplified = caption("zh-CN", "简体")
        let traditional = caption("zh-TW", "繁體")
        let roster = [traditional, caption("en", "English (auto-generated)"), simplified, english]
        #expect(DualSubtitlePreferences.match("en", in: roster) == english)
        #expect(DualSubtitlePreferences.match("zh-Hans", in: roster) == simplified)
        #expect(DualSubtitlePreferences.match("zh-Hans", in: [traditional]) == nil)
        #expect(DualSubtitlePreferences.match("en", in: []) == nil)
        #expect(DualSubtitlePreferences.secondaryOptions(in: [english], primary: english).isEmpty)
        #expect(DualSubtitlePreferences.secondaryOptions(in: [simplified], primary: nil) == [simplified])
    }

    @MainActor @Test func preferencesSurviveNewSettingsManager() {
        let defaults = UserDefaults.standard
        let previous = defaults.data(forKey: "dualSubtitlePreferences")
        defer { defaults.set(previous, forKey: "dualSubtitlePreferences") }
        defaults.removeObject(forKey: "dualSubtitlePreferences")
        let manager = SettingsManager()
        #expect(manager.dualSubtitlePreferences == DualSubtitlePreferences())
        let changed = DualSubtitlePreferences(enabled: false, primaryLanguage: "fr", secondaryLanguage: "de")
        manager.dualSubtitlePreferences = changed
        #expect(SettingsManager().dualSubtitlePreferences == changed)
    }

    @Test func backgroundMigrationAndWrappedRows() throws {
        let legacy = Data(#"{"enabled":false,"primaryLanguage":"fr","secondaryLanguage":"de","useSonnet":true}"#.utf8)
        var preferences = try JSONDecoder().decode(DualSubtitlePreferences.self, from: legacy)
        #expect(preferences.background == .perLine && !preferences.enabled && preferences.useSonnet == true)
        #expect(preferences.primaryLanguage == "fr" && preferences.secondaryLanguage == "de")
        let upper = BilingualSubtitleDocument.Cue(start: 150, end: 900, text: String(repeating: "A long English phrase ", count: 10))
        let lower = BilingualSubtitleDocument.Cue(start: 150, end: 900, text: "简短中文。")
        for background in BilingualSubtitleBackground.allCases {
            preferences.background = background
            let decoded = try JSONDecoder().decode(DualSubtitlePreferences.self, from: JSONEncoder().encode(preferences))
            #expect(decoded.background == background)
            let ass = try BilingualSubtitleDocument.render(primary: [upper], secondary: [lower], background: background)
            let events = ass.split(separator: "\n").filter { $0.hasPrefix("Dialogue: ") }
            let panels = events.filter { $0.hasPrefix("Dialogue: 0,") }
            let rows = events.filter { $0.hasPrefix("Dialogue: 1,") }
            #expect(rows.count >= 3)
            #expect(rows.first?.contains(#"\c&H00FFFF&"#) == true && rows.last?.contains(#"\c&HFFFFFF&"#) == true)
            #expect(events.allSatisfy { $0.contains(",0:00:01.50,0:00:09.00,") })
            switch background {
            case .perLine:
                try #require(panels.count == 1)
                #expect(panels[0].contains(#"\p1\c&H080808&\alpha&H40&}m "#))
                #expect(!panels[0].contains(" b "))
                #expect(rows.allSatisfy { $0.contains(#"\an8\pos(640,"#) })
                let textLeft = rows.compactMap { $0.components(separatedBy: #"\pos("#).last?.split(separator: ",").first }
                #expect(Set(textLeft).count == 1)
                // Every right-edge step first reaches the joint, then travels sideways at that exact Y.
                let drawing = try #require(panels[0].split(separator: "}").last)
                let moves = drawing.components(separatedBy: " l ").map { $0.split(separator: " ").compactMap { Int($0) } }
                let steps = moves.dropFirst(2).filter { $0.count == 4 }
                #expect(!steps.isEmpty && steps.allSatisfy { $0.count == 4 && $0[1] == $0[3] })
            case .sharedPanel:
                #expect(panels.count == 1)
            case .outline:
                #expect(panels.isEmpty && rows.allSatisfy { $0.contains(#"\bord1.6"#) })
            }
        }
    }

    @MainActor @Test func backgroundChangesUsePreparedTextAfterSourcesDisappear() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func fixture(_ language: String, text: String) throws -> Caption {
            let file = folder.appendingPathComponent(language + ".vtt")
            try "WEBVTT\n\n00:00:00.000 --> 00:00:10.000\n\(text)\n".write(to: file, atomically: true, encoding: .utf8)
            return Caption(label: language, languageCode: language, url: file)
        }
        let en = try fixture("en", text: "English")
        let zh = try fixture("zh-Hans", text: "中文")
        let pair = BilingualCaptionPlayback.Selection(videoID: "fixture", primary: en, secondary: zh, source: en, hasGoogleFallback: false)
        let playback = BilingualCaptionPlayback()
        defer { playback.reset() }
        for style in [BilingualSubtitleBackground.sharedPanel, .perLine, .outline] {
            playback.update(pair, cacheAllowed: false, background: style, onFailure: { Issue.record("\($0)") }, onChange: {})
            let deadline = ContinuousClock.now.advanced(by: .seconds(4))
            var document = ""
            while ContinuousClock.now < deadline {
                if let file = playback.prepared?.url {
                    document = try String(contentsOf: file, encoding: .utf8)
                    if document.contains("; Yattee bilingual background: \(style.rawValue)\n") { break }
                }
                try await Task.sleep(for: .milliseconds(30))
            }
            try #require(document.contains("; Yattee bilingual background: \(style.rawValue)\n") && document.contains("中文"))
            if style == .sharedPanel {
                let legacy = document.replacingOccurrences(of: "; Yattee bilingual background: sharedPanel\n", with: "")
                let restyled = try #require(BilingualSubtitleDocument.restyled(legacy, background: .perLine))
                #expect(restyled.contains("English") && restyled.contains("中文"))
                let oldPerLine = document.replacingOccurrences(of: "background: sharedPanel", with: "background: perLine")
                let joined = try #require(BilingualSubtitleDocument.restyled(oldPerLine, background: .perLine))
                #expect(joined.contains("; Centered row backdrop v2"))
                #expect(BilingualSubtitleDocument.restyled(joined, background: .perLine) == nil)
                try FileManager.default.removeItem(at: en.url)
                try FileManager.default.removeItem(at: zh.url)
            }
        }
    }

    @Test func pipedCaptionParsing() throws {
        let data = Data(#"{"name":"English","code":"en-US","url":"/api/timedtext?token=a%2Bb&fmt=ttml","mimeType":"application/ttml+xml","autoGenerated":true}"#.utf8)
        let track = try JSONDecoder().decode(PipedSubtitle.self, from: data)
        let base = try #require(URL(string: "https://example.org"))
        let caption = try #require(track.caption(relativeTo: base))
        let malformed = try JSONDecoder().decode([PipedSubtitle].self, from: Data("[null,{\"url\":4}]".utf8))
        #expect(malformed.compactMap { $0.caption(relativeTo: base) }.isEmpty)
        #expect(caption.isAutoGenerated)
        #expect(caption.languageCode == "en-US")
        #expect(caption.url.absoluteString == "https://example.org/api/timedtext?token=a%2Bb&fmt=vtt")
    }

    @MainActor @Test func mpvDisplaysEachCombination() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        func fixture(_ code: String, _ line: String) throws -> Caption {
            let file = directory.appendingPathComponent("\(code).vtt")
            try "WEBVTT\n\n00:00:00.000 --> 00:00:09.000\n\(line)\n".write(to: file, atomically: true, encoding: .utf8)
            return Caption(label: line, languageCode: code, url: file)
        }

        let primary = try fixture("en", "English")
        let secondary = try fixture("zh-Hans", "中文")
        let client = MPVClient()
        try client.initialize()
        defer { client.destroy() }
        // No window or audio output required. The test reads the text actually
        // decoded by the same MPVKit binary the app links against.
        client.setProperty("vo", "null")
        client.setProperty("hwdec", "no")
        let selection = MPVSubtitleSelection()
        let clock = ContinuousClock()
        func verify(_ bottom: Caption?, _ top: Caption?) async throws {
            let deadline = clock.now.advanced(by: .seconds(6))
            repeat {
                let json = await client.getStringAsync("track-list") ?? "[]"
                let tracks = MPVClient.parseTrackList(json: json)
                if tracks.contains(where: { $0.type == .video }) {
                    selection.apply(on: client, primary: bottom, secondary: top, embeddedPrimary: nil, tracks: tracks)
                    let bottomText = await client.getStringAsync("sub-text") ?? ""
                    let topText = await client.getStringAsync("secondary-sub-text") ?? ""
                    if bottomText == (bottom?.label ?? ""), topText == (top?.label ?? "") {
                        let frame = try #require(client.subtitleFrame())
                        try #require(frame.height > 1 && frame.stride >= frame.width * 4)
                        try #require(frame.bgr0.count >= (frame.height - 1) * frame.stride + frame.width * 4)
                        func hasText(in rows: Range<Int>) -> Bool {
                            rows.contains { y in
                                (0..<frame.width).contains { x in frame.bgr0[y * frame.stride + x * 4] > 64 }
                            }
                        }
                        // The fixture is black, so white pixels can only come from the captions.
                        #expect(hasText(in: 0..<frame.height / 2) == (top != nil))
                        #expect(hasText(in: frame.height / 2..<frame.height) == (bottom != nil))
                        return
                    }
                }
                try await Task.sleep(for: .milliseconds(50))
            } while clock.now < deadline
            Issue.record("Timed out waiting for bottom \(bottom?.label ?? "off"), top \(top?.label ?? "off")")
        }

        let movie = try #require(Bundle(for: SubtitleFixtureBundle.self).url(forResource: "SubtitleBackdrop", withExtension: "mp4"))
        try client.loadFile(movie)
        try await verify(primary, secondary)
        try await verify(nil, secondary)
        try await verify(primary, nil)
        try await verify(nil, nil)
        selection.reset()
        try client.loadFile(movie)
        try await verify(primary, secondary)
    }
}

@Suite("Bilingual subtitle viewport")
struct ViewportSubtitleTests {
    @MainActor @Test func filledIPadKeepsGlyphsInsideTheRowBackdrop() async throws {
        let ass = try BilingualSubtitleDocument.render(
            primary: [.init(start: 0, end: 900, text: "When you return to the beginning of this long sentence, every word should still be visible.")],
            secondary: [.init(start: 0, end: 900, text: "暂停播放时，两行字幕应当居中显示在进度条上方。")],
            canvasWidth: BilingualSubtitleDocument.canvasWidth(videoWidth: 1180, videoHeight: 820))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("ass")
        defer { try? FileManager.default.removeItem(at: file) }
        try ass.write(to: file, atomically: true, encoding: .utf8)
        let movie = try #require(Bundle(for: SubtitleFixtureBundle.self).url(forResource: "CaptionViewport", withExtension: "mp4"))
        let client = MPVClient()
        try client.initialize()
        defer { client.destroy() }
        client.setProperty("vo", "null")
        client.setProperty("hwdec", "no")
        // Fill the iPad Air viewport from a wider movie using the player's source crop.
        let fill = MPVBackend.croppedSize(width: 1920, height: 820, visible: CGSize(width: 1180.0 / 1920.0, height: 1))
        client.setProperty("video-crop", "\(fill.width)x\(fill.height)")
        try client.loadFile(movie)
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        var added = false
        while ContinuousClock.now < deadline {
            if !added, let tracks = await client.getStringAsync("track-list"),
               MPVClient.parseTrackList(json: tracks).contains(where: { $0.type == .video }) {
                client.addSubtitleAsync(file)
                client.play()
                added = true
            }
            if added, let text = await client.getStringAsync("sub-text"), text.contains("进度条"),
               let frame = client.subtitleFrame() {
                try #require(frame.width == 1180 && frame.height == 820)
                var englishPixels = 0, chinesePixels = 0, uncovered = 0
                var firstX = frame.width, lastX = 0, lastY = 0
                for y in (frame.height / 2)..<frame.height {
                    var paperLeft = frame.width, paperRight = -1
                    var inkLeft = frame.width, inkRight = -1
                    for x in 0..<frame.width {
                        let i = y * frame.stride + x * 4
                        let b = frame.bgr0[i], g = frame.bgr0[i + 1], r = frame.bgr0[i + 2]
                        if max(b, g, r) < 80 { paperLeft = min(paperLeft, x); paperRight = x }
                        guard g > 185, r > 185 else { continue }
                        if b < 100 { englishPixels += 1 } else if b > 185 { chinesePixels += 1 } else { continue }
                        inkLeft = min(inkLeft, x)
                        inkRight = x
                    }
                    if inkRight >= 0 {
                        if inkLeft <= paperLeft || inkRight >= paperRight { uncovered += 1 }
                        firstX = min(firstX, inkLeft)
                        lastX = max(lastX, inkRight)
                        lastY = y
                    }
                }
                if englishPixels > 40 && chinesePixels > 40 {
                    #expect(uncovered == 0)
                    #expect(firstX > frame.width / 32 && lastX < frame.width * 31 / 32)
                    #expect(lastY < frame.height * 9 / 10)
                    return
                }
            }
            try await Task.sleep(for: .milliseconds(60))
        }
        Issue.record("Timed out waiting for both rendered subtitle colors")
    }

    @MainActor @Test func cropPreservesEnglishAndChineseGlyphProportions() async throws {
        let movie = try #require(Bundle(for: SubtitleFixtureBundle.self).url(forResource: "CaptionViewport", withExtension: "mp4"))
        var reference: [CGSize]?
        for width in [1458, 1180, 820] {
            let canvas = BilingualSubtitleDocument.canvasWidth(videoWidth: width, videoHeight: 820)
            let document = try BilingualSubtitleDocument.render(primary: [.init(start: 0, end: 900, text: "O")],
                secondary: [.init(start: 0, end: 900, text: "口")], canvasWidth: canvas)
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("ass")
            defer { try? FileManager.default.removeItem(at: file) }
            try document.write(to: file, atomically: true, encoding: .utf8)
            let client = MPVClient()
            try client.initialize()
            defer { client.destroy() }
            client.setProperty("vo", "null")
            client.setProperty("hwdec", "no")
            client.setProperty("video-crop", "\(width)x820")
            try client.loadFile(movie)
            let deadline = ContinuousClock.now.advanced(by: .seconds(8))
            var added = false, sizes: [CGSize] = []
            while sizes.isEmpty && ContinuousClock.now < deadline {
                if !added, let list = await client.getStringAsync("track-list"),
                   MPVClient.parseTrackList(json: list).contains(where: { $0.type == .video }) {
                    client.addSubtitleAsync(file)
                    client.play()
                    added = true
                }
                if added, let text = await client.getStringAsync("sub-text"), text.contains("口"), let frame = client.subtitleFrame() {
                    try #require(frame.width == width && frame.height == 820)
                    var boxes = [CGRect.null, CGRect.null]
                    for y in 410..<820 {
                        for x in (width/2 - 80)..<(width/2 + 80) {
                            let i = y * frame.stride + x * 4
                            let b = frame.bgr0[i], g = frame.bgr0[i+1], r = frame.bgr0[i+2]
                            guard r > 185, g > 185, b < 90 || b > 185 else { continue }
                            let n = b < 90 ? 0 : 1
                            boxes[n] = boxes[n].union(CGRect(x: x, y: y, width: 1, height: 1))
                        }
                    }
                    if boxes.allSatisfy({ !$0.isNull }) { sizes = boxes.map(\.size) }
                }
                if sizes.isEmpty { try await Task.sleep(for: .milliseconds(60)) }
            }
            try #require(sizes.count == 2)
            if let reference {
                for (before, after) in zip(reference, sizes) {
                    #expect(abs(before.width - after.width) <= 2 && abs(before.height - after.height) <= 2)
                }
            } else { reference = sizes }
        }
    }

    @Test func existingDownloadsUpgradeTheirLayoutInEveryBackgroundMode() throws {
        for style in BilingualSubtitleBackground.allCases {
            let current = try BilingualSubtitleDocument.render(primary: [.init(start: 0, end: 900, text: "Legacy")],
                secondary: [.init(start: 0, end: 900, text: "旧字幕")], background: style)
            let old = current.replacingOccurrences(of: "LayoutResX: 1280\nLayoutResY: 720\n", with: "")
            let updated = try #require(BilingualSubtitleDocument.restyled(old, background: style))
            #expect(updated == current)
            #expect(BilingualSubtitleDocument.restyled(updated, background: style) == nil)
        }
    }
}

private final class SubtitleFixtureBundle: NSObject {}

#if os(iOS)
@Suite("Player edge swipes", .enabled(if: Bundle(for: SubtitleFixtureBundle.self).url(forResource: "RunSideSwipes", withExtension: "txt") != nil))
struct PlayerSideSwipeTests {
    @MainActor @Test func realSwipesAdjustVolumeAndBrightness() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive })
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let app = AppEnvironment.shared
        let state = PlayerState()
        state.volume = 0.75
        let backend = MPVBackend()
        backend.volume = state.volume
        let screen = scene.screen
        let initialBrightness = screen.brightness
        screen.brightness = 0.75
        let view = PlayerControlsView(playerState: state, onPlayPause: {}, onSeek: { _ in },
            onSeekForward: { _ in }, onSeekBackward: { _ in }, isFullscreen: true,
            onVolumeChanged: { backend.volume = $0 }, activeLayout: LayoutPreset.defaultPreset().layout)
        window.rootViewController = UIHostingController(rootView: view.appEnvironment(app))
        window.windowLevel = .alert
        window.makeKeyAndVisible()
        defer {
            screen.brightness = initialBrightness
            window.isHidden = true
            previous?.makeKey()
        }
        let docs = URL.documentsDirectory
        for leading in [true, false] {
            let deadline = ContinuousClock.now.advanced(by: .seconds(15))
            while app.navigationCoordinator.playerSideSliderFrames[leading]?.isEmpty != false && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(60))
            }
            let rect = try #require(app.navigationCoordinator.playerSideSliderFrames[leading])
            try #require(!rect.isEmpty)
            let side = leading ? "volume" : "brightness"
            let request = ["x": rect.midX, "fromY": rect.midY - rect.height * 0.17, "toY": rect.midY + rect.height * 0.17]
            let start = leading ? Double(backend.volume) : screen.brightness
            try JSONEncoder().encode(request).write(to: docs.appendingPathComponent("swipe-" + side), options: .atomic)
            let end = ContinuousClock.now.advanced(by: .seconds(60))
            while (leading ? Double(backend.volume) : screen.brightness) > start - 0.12 && ContinuousClock.now < end {
                try await Task.sleep(for: .milliseconds(80))
            }
            try #require((leading ? Double(backend.volume) : screen.brightness) <= start - 0.12)
        }
        try Data("verified".utf8).write(to: docs.appendingPathComponent("side-swipes-verified"), options: .atomic)
    }
}
#endif
