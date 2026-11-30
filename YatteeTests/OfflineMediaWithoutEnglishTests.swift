// OfflineMediaWithoutEnglishTests.swift
// YatteeTests
// Download an actual MP4 from a loopback server and inspect the saved media.
#if os(iOS)
import Foundation
import AVFoundation
import Testing
@testable import Yattee

private final class DownloadFixtureBundle {}

@MainActor
@Suite(.enabled(if: Bundle(for: DownloadFixtureBundle.self).url(forResource: "RunDownloadFixture", withExtension: "txt") != nil))
struct OfflineMediaWithoutEnglishTests {
    @Test func downloadsPlayableMediaWithNoCaptionsAndWithOnlyChinese() async throws {
        let base = URL(string: "http://127.0.0.1:18769/")!
        let app = AppEnvironment.shared
        let manager = app.downloadManager
        let resolver = LinkVideoResolver(appEnvironment: app)
        let stream = Stream(url: base.appendingPathComponent("clip.mp4"), resolution: .p360,
                            format: "mp4", videoCodec: "avc1", audioCodec: "mp4a")
        let zh = Caption(label: "Chinese", languageCode: "zh-Hans", url: base.appendingPathComponent("zh.vtt"))
        for tracks in [[Caption](), [zh]] {
            let id = tracks.isEmpty ? "offline0001" : "offline0002"
            let video = YouTubeRecommendation(id: id, title: "Offline fixture").video
            try #require(manager.defaultsToBilingual(for: video))
            try await resolver.enqueueDownload(video: video, streams: [stream], captions: tracks, storyboards: [],
                                               quality: .sd360p, includeSubtitles: true)
            let deadline = ContinuousClock.now.advanced(by: .seconds(60))
            while let item = manager.download(for: video.id), item.status != .completed, ContinuousClock.now < deadline {
                try #require(item.status != .failed, "Download failed: \(item.error ?? "")")
                try await Task.sleep(for: .milliseconds(200))
            }
            let item = try #require(manager.download(for: video.id))
            try #require(item.status == .completed)
            let files = try #require(manager.videoAndStream(for: item))
            try #require(files.stream.url.isFileURL)
            let asset = AVURLAsset(url: files.stream.url)
            let playable = try await asset.load(.isPlayable)
            #expect(playable)
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            #expect(!videoTracks.isEmpty && !audioTracks.isEmpty)
            if tracks.isEmpty {
                #expect(files.captionURL == nil)
            } else {
                let file = try #require(files.captionURL)
                let text = try String(contentsOf: file, encoding: .utf8)
                #expect(file.isFileURL && text.contains("中文字幕"))
            }
            await manager.delete(item)
        }
    }
}
#endif
