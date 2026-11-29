//
//  IPadPlaybackRegression.swift
//  YatteeTests
//
//  Reads the simulator's displayed movie pixels and observes system PiP.
//

#if os(iOS) && targetEnvironment(simulator)
import Foundation
import AVKit
import Testing
import UIKit
@testable import Yattee

private final class PlaybackFixture: NSObject {}

@MainActor
enum IPadPlaybackRegression {
    static func checkSeekAndAutomaticPiP() async throws {
        let app = AppEnvironment.shared
        let service = app.playerService
        let settings = app.settingsManager
        let previousAutomatic = settings.automaticPiPEnabled
        let previousBackground = settings.backgroundPlaybackEnabled
        let previousIncognito = settings.incognitoModeEnabled
        let docs = URL.documentsDirectory
        let home = docs.appendingPathComponent("press-home-for-pip")
        let returned = docs.appendingPathComponent("returned-from-pip-home")
        let result = docs.appendingPathComponent("system-pip-home-result")
        for file in [home, returned, result] where FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.removeItem(at: file)
        }
        defer {
            try? FileManager.default.removeItem(at: home)
            try? FileManager.default.removeItem(at: returned)
            (service.currentBackend as? MPVBackend)?.stopPiP()
            service.stop()
            app.navigationCoordinator.isPlayerExpanded = false
            ExpandedPlayerWindowManager.shared.hide(animated: false)
            settings.automaticPiPEnabled = previousAutomatic
            settings.backgroundPlaybackEnabled = previousBackground
            settings.incognitoModeEnabled = previousIncognito
        }
        settings.incognitoModeEnabled = true
        settings.backgroundPlaybackEnabled = true
        settings.automaticPiPEnabled = false
        let url = try #require(Bundle(for: PlaybackFixture.self).url(forResource: "SeekColors", withExtension: "mp4"))
        let video = Video.metadataUnavailable(for: "seekColors1", title: "Seeking color bands")
        service.openVideo(video, stream: Yattee.Stream(url: url, format: "mp4"))
        try await wait("playing the local movie with its audio track") {
            service.state.currentTime > 0.1 && service.state.playbackState == .playing
        }
        let backend = try #require(service.currentBackend as? MPVBackend)
        try #require(!backend.allowsAutomaticPiP && !backend.automaticPiPSourceIsPrimed)
        let view = try #require(backend.playerView as? MPVSoftwareRenderView)
        func visibleColor() -> String? {
            guard let contents = view.layer.contents else { return nil }
            let image = contents as! CGImage
            guard image.bitsPerPixel == 32, let data = image.dataProvider?.data,
                  let pixels = CFDataGetBytePtr(data) else { return nil }
            let pixel = pixels + image.height / 2 * image.bytesPerRow + image.width / 2 * 4
            if pixel[0] > 150 && pixel[1] < 80 && pixel[2] < 80 { return "red" }
            if pixel[0] > 150 && pixel[1] > 150 && pixel[2] < 80 { return "yellow" }
            if pixel[0] < 80 && pixel[1] > 150 && pixel[2] < 80 { return "green" }
            if pixel[0] < 80 && pixel[1] < 80 && pixel[2] > 150 { return "blue" }
            return nil
        }
        service.pause(saveProgress: false)
        await service.seek(to: 0.2)
        try await wait("red starting frame before natural blue is reachable") {
            service.state.currentTime < 1 && visibleColor() == "red"
        }
        service.resume()
        await service.seek(to: 4.25)
        try await wait("forward seek jumps to blue within two seconds", seconds: 2) {
            (4...6).contains(service.state.currentTime) && visibleColor() == "blue"
        }
        try await wait("video continues into yellow after the forward seek") { visibleColor() == "yellow" }
        await service.seek(to: 2.25)
        try await wait("backward seek presents green") { visibleColor() == "green" }
        try await wait("video continues into blue after the backward seek") { visibleColor() == "blue" }
        try Data("verified".utf8).write(to: docs.appendingPathComponent("seek-frames-verified"), options: .atomic)

        // Re-enable automatic PiP while this video is playing. The test never
        // invokes the manual PiP control or startPictureInPicture().
        settings.automaticPiPEnabled = true
        try await wait("player honors the automatic PiP preference") { backend.allowsAutomaticPiP }
        let supported = AVPictureInPictureController.isPictureInPictureSupported()
        if supported {
            try await wait("AVKit has a visible source with a current video sample") { backend.automaticPiPSourceIsPrimed }
        }
        // Leave sufficient playing time for even a cold host input driver.
        // A new seek flushes the inline source, so await a fresh sample first.
        if service.state.currentTime > 12 || service.state.playbackState == .ended {
            await service.seek(to: 8.2)
            service.resume()
            try await wait("playing with time remaining before Home") {
                (8..<12).contains(service.state.currentTime) && service.state.playbackState == .playing
                    && (!supported || backend.automaticPiPSourceIsPrimed)
            }
        }
        let eligibilityDeadline = ContinuousClock.now.advanced(by: .seconds(5))
        while supported && !backend.isPiPPossible && ContinuousClock.now < eligibilityDeadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        let possible = backend.isPiPPossible
        let starts = backend.systemPiPStarts
        let beforeHome = service.state.currentTime
        try #require(service.state.playbackState == .playing && service.state.duration - beforeHome >= 10)
        try Data("ready".utf8).write(to: home, options: .atomic)
        try await wait("physical simulator Home button and foreground restore", seconds: 140) {
            FileManager.default.fileExists(atPath: returned.path)
        }
        let outcome: String
        if backend.systemPiPStarts > starts {
            outcome = "started"
        } else if !supported || !possible {
            outcome = "unavailable on simulator: AVKit supported=\(supported), possible=\(possible), primed=\(backend.automaticPiPSourceIsPrimed)"
        } else {
            outcome = "failed: AVKit reported possible; physical Home did not produce didStartPictureInPicture"
        }
        print("System PiP result: \(outcome), position before Home=\(beforeHome), now=\(service.state.currentTime)")
        try Data(outcome.utf8).write(to: result, options: .atomic)
        try #require(!outcome.hasPrefix("failed"), "\(outcome)")
    }

    private static func wait(_ label: String, seconds: Int = 25, for condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
        while !condition() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(70))
        }
        try #require(condition(), "\(label)")
    }
}
#endif
