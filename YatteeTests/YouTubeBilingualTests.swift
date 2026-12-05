//
//  YouTubeBilingualTests.swift
//  YatteeTests
//
//  Translation origin, bilingual layout and recommendation handoff regression tests.
//

import Foundation
import CoreText
import Testing
@testable import Yattee

@Suite("YouTube bilingual playback", .serialized)
struct YouTubeBilingualTests {
    private let english = "WEBVTT\nLanguage: en\n\n00:00:00.000 --> 00:00:20.000\nHello <00:00:01.010><c>world</c>\n"
    private let chinese = "WEBVTT\nLanguage: zh-Hans\n\n00:00:00.000 --> 00:00:20.000\n你好，世界\n"

    @Test func rejectsEnglishReturnedForChinese() {
        #expect(!YouTubeTranslatedCaptions.verified(english, target: "zh-Hans"))
        #expect(YouTubeTranslatedCaptions.verified(chinese, target: "zh-Hans"))
        #expect(!YouTubeTranslatedCaptions.verified("<html>Sign in</html>", target: "zh-Hans"))
    }

    @Test func selectsYouTubeTranslationAndPreservesSignedQuery() throws {
        let html = #"<script>var ytInitialPlayerResponse = {"captions":{"playerCaptionsTracklistRenderer":{"captionTracks":[{"languageCode":"en","baseUrl":"https://www.youtube.com/api/timedtext?s=a%2Bb&fmt=json3","isTranslatable":true}],"translationLanguages":[{"languageCode":"zh-Hans"}]}}};</script>"#
        let url = try YouTubeTranslatedCaptions.translationURL(html: html, source: "en", target: "zh-Hans")
        #expect(url.absoluteString == "https://www.youtube.com/api/timedtext?s=a%2Bb&tlang=zh-Hans&fmt=vtt")
        let xmlURL = try YouTubeTranslatedCaptions.translationURL(html: html.replacingOccurrences(of: "fmt=json3", with: "fmt=srv1"), source: "en", target: "zh-Hans")
        #expect(xmlURL.absoluteString == "https://www.youtube.com/api/timedtext?s=a%2Bb&tlang=zh-Hans&fmt=srv1")
    }

    @Test func usesPublishedSimplifiedTrackEvenIfTheBackendOnlyListedEnglish() throws {
        let html = #"<script>var ytInitialPlayerResponse = {"captions":{"playerCaptionsTracklistRenderer":{"captionTracks":[{"languageCode":"zh-Hans","baseUrl":"https://www.youtube.com/api/timedtext?v=example&lang=zh-Hans"}]}}};</script>"#
        let url = try YouTubeTranslatedCaptions.translationURL(html: html, source: "en", target: "zh-Hans")
        #expect(!url.absoluteString.contains("tlang="))
        #expect(url.absoluteString.contains("lang=zh-Hans"))
    }

    @Test func decodesTimedTranscriptWithoutMislabelingEnglish() throws {
        let xml = #"<transcript><text start="1.5" dur="2">咖啡 &amp;amp; 牛奶</text></transcript>"#
        let vtt = try YouTubeTimedTranscript.webVTT(xml, language: "zh-Hans")
        let cues = BilingualSubtitleDocument.cues(vtt)
        #expect(cues.map(\.text) == ["咖啡 & 牛奶"])
        #expect(cues.first?.start == 150 && cues.first?.end == 350)
        #expect(YouTubeTranslatedCaptions.verified(vtt, target: "zh-Hans"))
        let ignored = try YouTubeTimedTranscript.webVTT(xml.replacingOccurrences(of: "咖啡 &amp;amp; 牛奶", with: "Coffee"), language: "zh-Hans")
        #expect(!YouTubeTranslatedCaptions.verified(ignored, target: "zh-Hans"))
    }

    @Test func prefersPublishedChineseThenFirstTranslationOption() {
        let google = Caption.googleTranslation(target: "zh-Hans")
        let youtube = Caption.youtubeTranslation(target: "zh-Hans")
        let native = Caption(label: "Chinese (auto-generated)", languageCode: "zh-Hans", url: URL(string: "https://example.org/zh")!)
        #expect(DualSubtitlePreferences.match("zh-Hans", in: [youtube, google]) == youtube)
        #expect(DualSubtitlePreferences.match("zh-Hans", in: [google, native, youtube]) == native)
    }

    @Test func sonnetMatchesIDsAndRejectsDuplicateOrTruncatedCues() throws {
        typealias Cue = BilingualSubtitleDocument.Cue
        let source = [Cue(start: 14, end: 88, text: "Cold"), Cue(start: 90, end: 155, text: "brew")][...]
        func response(_ text: String, stop: String = "end_turn") throws -> Data {
            try JSONSerialization.data(withJSONObject: ["stop_reason": stop, "content": [["type": "text", "text": text]]])
        }
        let content = #"{"lines":[{"id":1,"text":"咖啡"},{"id":0,"text":"冷萃"}]}"#
        let output = try SonnetSubtitleTranslation.aligned(response(content), cues: source)
        #expect(output == [Cue(start: 14, end: 88, text: "冷萃"), Cue(start: 90, end: 155, text: "咖啡")])
        #expect(throws: SonnetSubtitleTranslation.Failure.self) {
            try SonnetSubtitleTranslation.aligned(response(content, stop: "max_tokens"), cues: source)
        }
        #expect(throws: SonnetSubtitleTranslation.Failure.self) {
            try SonnetSubtitleTranslation.aligned(response(content.replacingOccurrences(of: "1", with: "0")), cues: source)
        }
    }

    @Test func rollingCaptionsTranslateFreshWordsOnceWithOriginalTimes() {
        let rolling = """
        WEBVTT

        00:00:01.520 --> 00:00:03.000
        Hello<00:00:02.000><c> there.</c>

        00:00:03.000 --> 00:00:03.010
        Hello there.

        00:00:03.010 --> 00:00:04.000
        Hello there.
        Cold<00:00:03.500><c> brew.</c>
        """
        let cues = GoogleSubtitleTranslation.phrases(rolling)
        #expect(cues.map(\.text) == ["Hello there.", "Cold brew."])
        #expect(cues.map(\.start) == [152, 301])
        #expect(cues.map(\.end) == [301, 400])
    }

    @Test func nativeSubtitleFontContainsDistinctChineseGlyphs() throws {
        let url = try #require(Bundle.main.url(forResource: "NotoSansCJKsc-Regular", withExtension: "otf", subdirectory: "SubtitleFonts"))
        let descriptors = try #require(CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor])
        let descriptor = try #require(descriptors.first)
        let font = CTFontCreateWithFontDescriptor(descriptor, 28, nil)
        let family = CTFontCopyFamilyName(font) as String
        let ass = try BilingualSubtitleDocument.render(primary: english, secondary: chinese)
        #expect(ass.contains("\\fn" + family))
        let characters = Array("你好世界".utf16)
        var glyphs = Array(repeating: CGGlyph(0), count: characters.count)
        #expect(CTFontGetGlyphsForCharacters(font, characters, &glyphs, characters.count))
        #expect(Set(glyphs).count == characters.count)
    }

    @Test func cdnRangesValidateOffsetsAndDiscardOnlyAnIncompleteTail() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let block = CDNDownloadRange.block
        let url = try #require(URL(string: "https://example.googlevideo.com/videoplayback?clen=\(block + 3)&itag=136&lmt=123"))
        let range = try #require(CDNDownloadRange(url: url, downloadID: UUID(), phase: "video", directory: directory))
        let chunk = directory.appendingPathComponent("response")
        try Data(repeating: 0x37, count: Int(block)).write(to: chunk)
        try range.append(chunk, offset: 0, contentRange: "bytes 0-\(block-1)/\(range.total)")
        #expect(throws: URLError.self) { try range.append(chunk, offset: 0, contentRange: nil) }
        let file = try FileHandle(forWritingTo: range.partial)
        try file.seekToEnd()
        try file.write(contentsOf: Data([0]))
        try file.close()
        #expect(try range.nextOffset() == block)
        try Data([1, 2, 3]).write(to: chunk)
        try range.append(chunk, offset: block, contentRange: "bytes \(block)-\(block+2)/\(range.total)")
        #expect(try range.nextOffset() == range.total)
        #expect(try Data(contentsOf: range.partial).suffix(3) == Data([1, 2, 3]))
    }

    @Test func offlineEncodeKeepsResolutionFrameRateAndHardwareDecode() {
        func stream(_ codec: String, _ size: Int64, fps: Int = 30, resolution: StreamResolution = .p720) -> Yattee.Stream {
            Yattee.Stream(url: URL(fileURLWithPath: "/movie"), resolution: resolution, format: "mp4",
                   videoCodec: codec, fileSize: size, fps: fps)
        }
        let large = stream("vp9", 50)
        let compact = stream("h264", 26)
        let variants = [stream("av01", 15), stream("h264", 10, fps: 24), stream("h264", 5, resolution: .p360), compact]
        #expect(large.smallerOfflineVariant(in: variants) { $0 == "h264" } == compact)
    }

    @Test func offlineBatchesKeepCueOrder() async throws {
        let cues = (0..<97).map { BilingualSubtitleDocument.Cue(start: $0 * 100, end: ($0 + 1) * 100, text: "Line " + String($0)) }
        let translated = try await OfflineBilingualCaptions.translateBatches(cues) { batch in
            if batch.startIndex == 0 { try await Task.sleep(for: .milliseconds(20)) }
            return Array(batch)
        }
        #expect(translated == cues)
    }

    @MainActor @Test func nativeFrameHasYellowOverWhiteAtBottom() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ass")
        let content = try BilingualSubtitleDocument.render(primary: english, secondary: chinese)
        try content.write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let player = MPVClient()
        try player.initialize()
        defer { player.destroy() }
        player.setProperty("vo", "null")
        player.setProperty("hwdec", "no")
        let movie = try #require(Bundle(for: BilingualFixture.self).url(forResource: "SubtitleBackdrop", withExtension: "mp4"))
        try player.loadFile(movie)
        let selection = MPVSubtitleSelection()
        let caption = Caption(label: "Bilingual", languageCode: "en", url: file)
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        repeat {
            let tracks = MPVClient.parseTrackList(json: await player.getStringAsync("track-list") ?? "[]")
            if tracks.contains(where: { $0.type == .video }) {
                selection.apply(on: player, primary: caption, secondary: nil, embeddedPrimary: nil, tracks: tracks)
                if let frame = player.subtitleFrame() {
                    var yellow: [Int] = [], white: [Int] = []
                    for y in 0..<frame.height {
                        for x in 0..<frame.width {
                            let i = frame.stride*y + 4*x
                            let b = frame.bgr0[i], g = frame.bgr0[i+1], r = frame.bgr0[i+2]
                            if r > 135 && g > 135 && b < 75 { yellow.append(y) }
                            if r > 135 && g > 135 && b > 135 { white.append(y) }
                        }
                    }
                    if let top = yellow.min(), let low = white.max(), top > frame.height / 2, low > (yellow.max() ?? 0) {
                        // Both fixture lines cross center. At their joint (648/720), the black movie
                        // must show one uniform translucent fill above, on and below the boundary.
                        let reds = [642, 646, 650].map { y in
                            Int(frame.bgr0[(y * frame.height / 720) * frame.stride + (frame.width / 2) * 4 + 2])
                        }
                        #expect(reds.allSatisfy { (4...8).contains($0) })
                        #expect((reds.max() ?? 0) - (reds.min() ?? 0) <= 1)
                        return
                    }
                }
            }
            try await Task.sleep(for: .milliseconds(70))
        } while ContinuousClock.now < deadline
        Issue.record("No bottom-aligned yellow English line above a white Chinese line in mpv output")
    }

    #if os(iOS)


    @Test func offlineQuickActionTracksProgressAndResumesExistingDownloads() {
        #expect(OfflineSaveState(status: nil, preparing: false, progress: nil) == .available)
        #expect(OfflineSaveState(status: nil, preparing: true, progress: nil) == .preparing)
        #expect(OfflineSaveState(status: .queued, preparing: true, progress: nil) == .queued)
        let known = DownloadProgressInfo(progress: 0.42, isIndeterminate: false)
        #expect(OfflineSaveState(status: .downloading, preparing: false, progress: known) == .downloading(42))
        let unknown = DownloadProgressInfo(progress: 0, isIndeterminate: true)
        #expect(OfflineSaveState(status: .downloading, preparing: false, progress: unknown) == .downloading(nil))
        #expect(OfflineSaveState(status: .paused, preparing: false, progress: nil).canStart)
        #expect(OfflineSaveState(status: .failed, preparing: false, progress: nil).canStart)
        #expect(!OfflineSaveState(status: .completed, preparing: true, progress: nil).canStart)
        #expect(!OfflineSaveState.downloading(42).canStart)
    }

    @MainActor @Test func libraryKeepsBookmarksWatchLaterAndPlaylistOrder() throws {
        let data = try DataManager.preview()
        let a = YouTubeRecommendation(id: "c1UbW3cKGe0", title: "Cold brew").video
        let b = YouTubeRecommendation(id: "zjkBMFhNj_g", title: "Lecture").video
        let initialPlaylistCount = data.playlists().count
        #expect(!data.isInWatchLater(a))
        #expect(data.playlists().count == initialPlaylistCount)
        let later = data.watchLaterPlaylist()
        data.addToPlaylist(a, playlist: later)
        data.addToPlaylist(a, playlist: later)
        #expect(data.isInWatchLater(a))
        #expect(!data.isInWatchLater(b))
        #expect(data.watchLaterPlaylist().sortedItems.filter { $0.videoID == a.id.videoID }.count == 1)
        data.addBookmark(for: b)
        #expect(data.isBookmarked(videoID: b.id.videoID))
        let list = data.createPlaylist(title: "Test")
        for video in [a,b] { data.addToPlaylist(video, playlist: list) }
        data.reorderPlaylist(list, itemIDs: list.sortedItems.reversed().map(\.id))
        #expect(data.playlist(forID: list.id)?.sortedItems.map(\.videoID) == [b.id.videoID, a.id.videoID])
    }

    @Test func recommendationsAreDeduplicatedAndRejectForeignLinks() {
        let raw = #"[{"id":"a_B-c9d8e7F","title":"One"},{"id":"a_B-c9d8e7F","title":"Again"},{"id":"https://other","title":"Other"}]"#
        #expect(YouTubeRecommendation.decode(Data(raw.utf8)).map(\.title) == ["One"])
    }
    #endif
}

private final class BilingualFixture: NSObject {}

#if os(iOS) && targetEnvironment(simulator)
private var runLiveAcceptance: Bool {
    Bundle(for: BilingualFixture.self).url(forResource: "RunLiveAcceptance", withExtension: "txt") != nil
}
private let stagedSource = URL(string: "http://127.0.0.1:18765")!

private func coldBrewSource() async -> URL {
    let metadata = stagedSource.appendingPathComponent("api/v1/videos/c1UbW3cKGe0")
    var request = URLRequest(url: metadata, timeoutInterval: 3)
    request.httpMethod = "HEAD"
    if let (_, response) = try? await URLSession.shared.data(for: request),
       (response as? HTTPURLResponse)?.statusCode == 200 {
        print("Cold Brew source: runner-staged original media and transcript")
        return stagedSource
    }
    print("Cold Brew source: live public Invidious")
    return URL(string: "https://yt.chocolatemoo53.com")!
}

@MainActor private func useSource(_ url: URL, in app: AppEnvironment) -> @MainActor () -> Void {
    let manager = app.instancesManager
    let enabled = manager.enabledInstances
    for source in enabled { manager.toggleEnabled(source) }
    let source = Instance(type: .invidious, url: url)
    manager.add(source)
    let sponsors = app.settingsManager.sponsorBlockEnabled
    let dislikes = app.settingsManager.returnYouTubeDislikeEnabled
    app.settingsManager.sponsorBlockEnabled = false
    app.settingsManager.returnYouTubeDislikeEnabled = false
    return {
        app.playerService.stop()
        manager.remove(source)
        for source in enabled { manager.toggleEnabled(source) }
        app.settingsManager.sponsorBlockEnabled = sponsors
        app.settingsManager.returnYouTubeDislikeEnabled = dislikes
    }
}

@Suite("Weak network playback", .enabled(if: Bundle(for: BilingualFixture.self).url(forResource: "RunWeakNetwork", withExtension: "txt") != nil))
struct WeakNetworkPlaybackTests {
    @MainActor @Test func playsAfterTwoTemporaryFailuresAndDelayedFirstFrame() async throws {
        let app = AppEnvironment.shared
        let restore = useSource(URL(string: "http://127.0.0.1:18772")!, in: app)
        defer { restore() }
        let player = app.playerService
        player.openVideo(Video.metadataUnavailable(for: "slowNetwork", title: "Slow playback"))
        let deadline = ContinuousClock.now.advanced(by: .seconds(75))
        while ContinuousClock.now < deadline {
            if case .failed(let error) = player.state.playbackState {
                Issue.record("Player failed: \(error)")
                return
            }
            if player.state.playbackState == .playing && player.state.currentTime > 0.5 { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        Issue.record("Playback did not advance after the connection recovered")
    }
}

@Suite("iPad system playback", .serialized, .enabled(if: runLiveAcceptance)) struct YouTubeSystemPlaybackTests {
    @MainActor @Test func seekUpdatesDisplayedVideoWhileAudioContinues() async throws {
        try await IPadPlaybackRegression.checkSeekAndAutomaticPiP()
    }
}

@Suite("iPad queue interaction", .serialized, .enabled(if: runLiveAcceptance)) struct YouTubeQueueInteractionTests {
    @MainActor @Test func playerOpensFullscreenAndReordersUpNext() async throws {
        try await IPadPlayerAcceptance.checkFullscreenAndQueueDrag()
    }
}

@Suite("iPad offline playback", .serialized, .enabled(if: runLiveAcceptance)) struct YouTubeOfflinePlaybackTests {
    @MainActor @Test
    func downloadColdBrewThenPlayLocally() async throws {
        let app = AppEnvironment.shared
        let instance = Instance(type: .invidious, url: await coldBrewSource())
        let card = YouTubeRecommendation(id: "c1UbW3cKGe0", title: "Cold Brew")
        let manager = app.downloadManager
        defer { app.playerService.stop() }
        try await manager.autoEnqueue(card.video, preferredQuality: .sd360p, preferredAudioLanguage: "en",
            preferredSubtitlesLanguage: nil, includeSubtitles: true, contentService: app.contentService,
            instance: instance)
        let deadline = Date().addingTimeInterval(240)
        while Date() < deadline {
            if let download = manager.download(for: card.video.id) {
                try #require(download.status != .failed, "Download failed: \(download.error ?? "")")
                if download.status == .completed {
                    let files = try #require(manager.videoAndStream(for: download))
                    let captions = try #require(files.captionURL)
                    try #require(files.stream.url.isFileURL && (files.audioStream?.url.isFileURL ?? true) && captions.isFileURL)
                    let text = try String(contentsOf: captions, encoding: .utf8)
                    try #require(text.contains(#"\c&H00FFFF&"#) && text.range(of: #"\p{Han}"#, options: .regularExpression) != nil)
                    let player = app.playerService
                    // Reproduce a download selected while its old online player is
                    // stalled. Disable the configured video sources during playback.
                    let instances = app.instancesManager.instances.filter(\.isEnabled)
                    for source in instances { app.instancesManager.toggleEnabled(source) }
                    let previousResume = app.settingsManager.resumeAction
                    defer {
                        app.settingsManager.resumeAction = previousResume
                        for source in instances { app.instancesManager.toggleEnabled(source) }
                    }
                    app.settingsManager.resumeAction = .startFromBeginning
                    player.stop()
                    player.state.setCurrentVideo(card.video, stream: .init(url: URL(string: "https://offline.invalid/video")!, format: "mp4"))
                    player.state.setPlaybackState(.buffering)
                    app.navigationCoordinator.isPlayerExpanded = false
                    ExpandedPlayerWindowManager.shared.hide(animated: false)
                    app.navigationCoordinator.router.popToRoot(.home)
                    app.navigationCoordinator.router.select(.home)
                    app.navigationCoordinator.navigate(to: .downloads)
                    let tapRequest = URL.documentsDirectory.appendingPathComponent("tap-completed-download")
                    try Data(download.id.uuidString.utf8).write(to: tapRequest, options: .atomic)
                    let opened = URL.documentsDirectory.appendingPathComponent("offline-source-opened")
                    var openedLocal = false
                    var sought = false
                    let playback = Date().addingTimeInterval(75)
                    while Date() < playback {
                        if !openedLocal, player.state.currentStream?.url.standardizedFileURL == files.stream.url.standardizedFileURL {
                            try Data("opened".utf8).write(to: opened, options: .atomic)
                            openedLocal = true
                        }
                        if !sought, player.state.playbackState == .playing,
                           player.state.currentStream?.url.standardizedFileURL == files.stream.url.standardizedFileURL,
                           player.state.currentTime > 0.2 {
                            await player.seek(to: 340)
                            sought = true
                        }
                        if sought, player.state.currentTime > 340.1,
                           player.state.currentStream?.url.standardizedFileURL == files.stream.url.standardizedFileURL,
                           player.state.currentAudioStream?.url.standardizedFileURL == files.audioStream?.url.standardizedFileURL,
                           player.embeddedTracks.contains(where: { $0.isSelected && ($0.externalFilename == captions.path || $0.externalFilename == captions.absoluteString) }) {
                            player.stop()
                            manager.saveDownloadsImmediately()
                            try Data("verified".utf8).write(to: URL.documentsDirectory.appendingPathComponent("offline-verified"))
                            return
                        }
                        try await Task.sleep(for: .milliseconds(150))
                    }
                    let state = player.state
                    let selectedTracks = player.embeddedTracks.filter(\.isSelected).map { $0.externalFilename.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "embedded" }
                    print("Offline diagnostic: state=\(state.playbackState), position=\(state.currentTime), sought=\(sought), video=\(state.currentStream?.url.lastPathComponent ?? "nil") expected=\(files.stream.url.lastPathComponent), audio=\(state.currentAudioStream?.url.lastPathComponent ?? "nil") expected=\(files.audioStream?.url.lastPathComponent ?? "nil"), selected=\(selectedTracks), expected subtitle=\(captions.lastPathComponent)")
                    Issue.record("Local playback failed to advance with its saved bilingual track: \(player.state.errorMessage ?? "no player error")")
                    return
                }
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        Issue.record("Bilingual download never reached completion")
    }
}

@Suite("iPad live playback", .serialized, .enabled(if: runLiveAcceptance)) struct YouTubeLivePlaybackTests {
    @MainActor @Test
    func coldBrewRecommendationShowsBilingualCaptions() async throws {
        let app = AppEnvironment.shared
        let player = app.playerService
        let sourceURL = await coldBrewSource()
        let restore = useSource(sourceURL, in: app)
        defer { restore() }
        let resume = app.settingsManager.resumeAction
        app.settingsManager.resumeAction = .startFromBeginning
        defer { app.settingsManager.resumeAction = resume }
        let navigation = app.navigationCoordinator
        let card = YouTubeRecommendation(id: "c1UbW3cKGe0", title: "The Cold Brew Recipe You Should Be Making")
        let saved = try JSONEncoder().encode(navigation.youtubeRecommendations.rows)
        defer {
            if !navigation.youtubeRecommendations.replace(with: saved) { navigation.youtubeRecommendations.clear() }
        }
        let imported = try JSONEncoder().encode([card])
        try #require(navigation.youtubeRecommendations.replace(with: imported, fromSafari: true))
        navigation.isPlayerExpanded = false
        navigation.router.popToRoot(.home)
        navigation.router.select(.home)
        try Data("ready".utf8).write(to: URL.documentsDirectory.appendingPathComponent("tap-cold-brew"))
        // The runner taps the accessible recommendation button while this hosted test observes mpv.
        let deadline = ContinuousClock.now.advanced(by: .seconds(80))
        while ContinuousClock.now < deadline {
            guard player.state.currentVideo?.id.videoID == card.id else {
                try await Task.sleep(for: .milliseconds(35))
                continue
            }
            let tracks = player.embeddedTracks.filter { $0.type == .sub && $0.isSelected }
            for track in tracks {
                try #require(track.externalFilename?.hasSuffix(".ass") == true, "Raw caption selected at \(player.state.currentTime)s")
            }
            if let backend = player.currentBackend as? MPVBackend,
               let displayed = await backend.displayedSubtitleText(), !displayed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let shownAt = player.state.currentTime
                let source = try #require(player.currentCaption)
                if sourceURL == stagedSource {
                    try #require(player.state.currentStream?.url.host == sourceURL.host)
                    try #require(source.url.absoluteURL.host == sourceURL.host)
                }
                let file = try #require(player.bilingualPlayback.prepared?.url)
                try #require(source.baseLanguageCode == "en")
                try #require(player.secondaryCaption.map { DualSubtitlePreferences.languageKey($0.languageCode) } == "zh-Hans")
                try #require(tracks.contains { $0.externalFilename == file.path || $0.externalFilename == file.absoluteString })
                let document = try String(contentsOf: file, encoding: .utf8)
                let events = document.components(separatedBy: .newlines).filter { $0.hasPrefix("Dialogue: ") }
                let first = try #require(events.first)
                let interval = first.components(separatedBy: ",")[1...2]
                let firstEvents = events.prefix { $0.components(separatedBy: ",")[1...2].elementsEqual(interval) }
                let english = try #require(firstEvents.first { $0.contains(#"\c&H00FFFF&"#) })
                let chinese = try #require(firstEvents.first { $0.contains(#"\c&HFFFFFF&"#) })
                let panels = firstEvents.filter { $0.hasPrefix("Dialogue: 0,") }
                let textRows = firstEvents.filter { $0.hasPrefix("Dialogue: 1,") }
                try #require(document.contains("; Yattee bilingual background: perLine\n"))
                try #require(panels.count == 1 && textRows.count >= 2)
                try #require(panels[0].contains(#"\p1\c&H080808&\alpha&H40&}m 0 0 l "#) && !panels[0].contains(" b "))
                let upper = try #require(english.components(separatedBy: "}").last?.trimmingCharacters(in: .whitespaces))
                let lower = try #require(chinese.components(separatedBy: "}").last?.trimmingCharacters(in: .whitespaces))
                try #require(!upper.isEmpty && lower.range(of: #"\p{Han}"#, options: .regularExpression) != nil)
                try #require(displayed.contains(upper) && displayed.contains(lower), "First text displayed by mpv: \(displayed)")
                func seconds(_ field: String) -> Double { field.split(separator: ":").reduce(0) { $0 * 60 + (Double($1) ?? 0) } }
                let firstStart = seconds(interval[1])
                let firstEnd = seconds(interval[2])
                try #require(shownAt >= firstStart - 0.3 && shownAt < min(firstEnd + 0.3, firstStart + 0.5), "First cue shown at \(shownAt)s, expected \(firstStart)s")
                player.pause(saveProgress: false)
                let ready = URL.documentsDirectory.appendingPathComponent("cold-brew-preview-ready")
                let taken = URL.documentsDirectory.appendingPathComponent("cold-brew-preview-taken")
                try Data("ready".utf8).write(to: ready, options: .atomic)
                let screenshotDeadline = ContinuousClock.now.advanced(by: .seconds(6))
                while ContinuousClock.now < screenshotDeadline, !FileManager.default.fileExists(atPath: taken.path) {
                    try await Task.sleep(for: .milliseconds(60))
                }
                let raw = try await YouTubeTranslatedCaptions.read(source.url.absoluteURL, session: .shared)
                let original = try YouTubeTimedTranscript.webVTT(raw, language: source.languageCode)
                let sourceStart = try #require(BilingualSubtitleDocument.cues(original).first?.start)
                try #require(abs(firstStart - Double(sourceStart) / 100) <= 0.1, "Styled track skipped the opening source cue")
                try Data("verified".utf8).write(to: URL.documentsDirectory.appendingPathComponent("cold-brew-verified"))
                return
            }
            try await Task.sleep(for: .milliseconds(35))
        }
        Issue.record("Recommendation playback: time=\(player.state.currentTime), error=\(player.state.errorMessage ?? "none"), tracks=\(player.embeddedTracks.count), status=\(player.bilingualPlayback.message ?? "none")")
    }

    @MainActor @Test
    func longRecommendationSeekAndReopen() async throws {
        let app = AppEnvironment.shared
        let player = app.playerService
        let restore = useSource(stagedSource, in: app)
        defer { restore() }
        let watch = URL(string: "https://www.youtube.com/watch?v=zjkBMFhNj_g")!

        func activeBilingual(at t: Double) throws -> Bool {
            guard let file = player.bilingualPlayback.prepared?.url,
                  player.embeddedTracks.contains(where: { $0.isSelected && ($0.externalFilename == file.path || $0.externalFilename == file.absoluteString) }) else { return false }
            let text = try String(contentsOf: file, encoding: .utf8)
            func seconds(_ part: Substring) -> Double { part.split(separator: ":").reduce(0) { $0 * 60 + (Double($1) ?? 0) } }
            let active = text.split(separator: "\n").filter { line in
                guard line.hasPrefix("Dialogue: 1,") else { return false }
                let fields = line.split(separator: ",", maxSplits: 3)
                return fields.count == 4 && seconds(fields[1]) <= t && t < seconds(fields[2])
            }
            return active.contains { $0.contains(#"\c&H00FFFF&"#) } && active.contains {
                $0.contains(#"\c&HFFFFFF&"#) && $0.range(of: #"\p{Han}"#, options: .regularExpression) != nil
            }
        }
        func waitForPosition(_ target: Double) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(75))
            while ContinuousClock.now < deadline {
                if player.state.currentTime >= target, player.state.currentTime < target + 20,
                   player.state.playbackState == .playing { return }
                try await Task.sleep(for: .milliseconds(100))
            }
            Issue.record("Player failed to reach \(target)s; at \(player.state.currentTime)s, \(player.state.errorMessage ?? "no error")")
            throw URLError(.timedOut)
        }
        func waitForPair(seconds: Int) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
            while ContinuousClock.now < deadline {
                if try activeBilingual(at: player.state.currentTime) { return }
                try await Task.sleep(for: .milliseconds(80))
            }
            throw URLError(.timedOut)
        }
        app.navigationCoordinator.openYouTubeRecommendation(watch, in: app, startTime: 0)
        try await waitForPosition(1)
        try #require(player.state.currentStream?.url.host == "127.0.0.1" && player.state.duration >= 1800)
        try #require(player.currentCaption?.url.absoluteURL.host == "127.0.0.1")
        await player.seek(to: 1794)
        try await waitForPosition(1794)
        try await waitForPair(seconds: 5)
        let saved = player.state.currentTime
        player.stop()
        app.navigationCoordinator.openYouTubeRecommendation(watch, in: app)
        try await waitForPosition(floor(saved))
        try await waitForPair(seconds: 2)
        let proof = "\(ProcessInfo.processInfo.processIdentifier) \(player.state.currentTime)"
        try Data(proof.utf8).write(to: URL.documentsDirectory.appendingPathComponent("long-last-position"))
        try Data("verified".utf8).write(to: URL.documentsDirectory.appendingPathComponent("long-seek-reopen-verified"))
    }

    @MainActor @Test func editedPlaylistAdvancesWithLocalCaptions() async throws {
        let app = AppEnvironment.shared
        let downloads = app.downloadManager
        let player = app.playerService
        let data = app.dataManager
        let list = data.createPlaylist(title: "Offline sequence test")
        let movie = try #require(Bundle(for: BilingualFixture.self).url(forResource: "SubtitleBackdrop", withExtension: "mp4"))
        let folder = downloads.downloadsDirectory()
        let english = "WEBVTT\n\n00:00:00.000 --> 00:00:10.000\nEnglish.\n"
        let chinese = "WEBVTT\n\n00:00:00.000 --> 00:00:10.000\n中文字幕。\n"
        let ass = try BilingualSubtitleDocument.render(primary: english, secondary: chinese)
        var files: [URL] = []
        var ids: [UUID] = []
        defer {
            player.stop()
            downloads.completedDownloads.removeAll { ids.contains($0.id) }
            data.deletePlaylist(list)
            for file in files { try? FileManager.default.removeItem(at: file) }
        }
        for id in ["testClip0001", "testClip0002"] {
            let video = Video.metadataUnavailable(for: id, title: id)
            data.addToPlaylist(video, playlist: list)
            var item = Download(video: video, quality: "360p", formatID: "mp4", streamURL: movie)
            let local = folder.appendingPathComponent(item.id.uuidString + ".mp4")
            let subtitle = folder.appendingPathComponent(item.id.uuidString + "_en-zh.ass")
            files += [local, subtitle]
            try FileManager.default.copyItem(at: movie, to: local)
            try ass.write(to: subtitle, atomically: true, encoding: .utf8)
            item.localVideoPath = local.lastPathComponent
            item.localCaptionPath = subtitle.lastPathComponent
            item.status = .completed
            downloads.completedDownloads.append(item)
            ids.append(item.id)
        }
        data.reorderPlaylist(list, itemIDs: list.sortedItems.reversed().map(\.id))
        let ordered = list.sortedItems.map { $0.toVideo() }
        app.queueManager.playFromList(videos: ordered, index: 0, queueSource: nil)
        for video in ordered {
            let deadline = Date().addingTimeInterval(45)
            var started = false
            while Date() < deadline {
                if player.state.currentVideo?.id == video.id,
                   player.state.currentStream?.url.isFileURL == true, player.state.currentTime > 0.1,
                   player.embeddedTracks.contains(where: { $0.isSelected && $0.externalFilename?.hasSuffix("_en-zh.ass") == true }) {
                    started = true
                    break
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            try #require(started, "Expected the next local video and its subtitle track")
            if video.id == ordered.first?.id { app.navigationCoordinator.isPlayerExpanded = false }
        }
        try Data("verified".utf8).write(to: URL.documentsDirectory.appendingPathComponent("ordered-playback-verified"))
    }
}

@Suite("iPad app relaunch", .enabled(if: runLiveAcceptance)) struct YouTubeAppRelaunchTests {
    @MainActor @Test
    func restoredAfterAppExit() async throws {
        let app = AppEnvironment.shared
        let player = app.playerService
        let proof = try String(contentsOf: URL.documentsDirectory.appendingPathComponent("long-last-position"), encoding: .utf8).split(separator: " ")
        try #require(proof.count == 2 && String(proof[0]) != String(ProcessInfo.processInfo.processIdentifier))
        let t = try #require(Double(proof[1]))
        let restore = useSource(stagedSource, in: app)
        defer { restore() }
        let url = URL(string: "https://www.youtube.com/watch?v=zjkBMFhNj_g")!
        app.navigationCoordinator.openYouTubeRecommendation(url, in: app)
        let deadline = Date().addingTimeInterval(90)
        var playingSince: Date?
        while Date() < deadline {
            let current = player.state.currentTime
            if current >= floor(t), current < t+18, player.state.playbackState == .playing {
                try #require(player.state.currentStream?.url.host == "127.0.0.1")
                if playingSince == nil { playingSince = .now }
                if let file = player.bilingualPlayback.prepared?.url,
                   player.embeddedTracks.contains(where: { $0.isSelected && ($0.externalFilename == file.path || $0.externalFilename == file.absoluteString) }) {
                    let rows = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").filter { row in
                        let fields = row.split(separator: ",", maxSplits: 3)
                        func seconds(_ f: Substring) -> Double { f.split(separator: ":").reduce(0) { $0 * 60 + (Double($1) ?? 0) } }
                        return row.hasPrefix("Dialogue: 1,") && fields.count == 4 && seconds(fields[1]) <= current && current < seconds(fields[2])
                    }
                    if rows.contains(where: { $0.contains(#"\c&H00FFFF&"#) }), rows.contains(where: { $0.contains(#"\c&HFFFFFF&"#) && $0.range(of: #"\p{Han}"#, options: .regularExpression) != nil }) {
                        try #require(Date().timeIntervalSince(playingSince!) <= 2)
                        try Data("verified".utf8).write(to: URL.documentsDirectory.appendingPathComponent("app-relaunch-verified"))
                        return
                    }
                }
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        Issue.record("New app process did not resume with bilingual captions")
    }
}
#endif
