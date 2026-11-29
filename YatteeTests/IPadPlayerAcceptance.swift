//
//  IPadPlayerAcceptance.swift
//  YatteeTests
//
//  Hosted iPad checks using a bundled movie and a native queue drag.
//

#if os(iOS) && targetEnvironment(simulator)
import Foundation
import Testing
import UIKit
@testable import Yattee

private final class IPadPlayerFixture: NSObject {}

@MainActor
enum IPadPlayerAcceptance {
    static func checkFullscreenAndQueueDrag() async throws {
        let app = AppEnvironment.shared
        let player = app.playerService
        let settings = app.settingsManager
        let navigation = app.navigationCoordinator
        let movie = try #require(Bundle(for: IPadPlayerFixture.self).url(forResource: "SubtitleBackdrop", withExtension: "mp4"))
        let stream = Yattee.Stream(url: movie, format: "mp4")
        let first = Video.metadataUnavailable(for: "queueOpen01", title: "Opening video")
        let second = Video.metadataUnavailable(for: "queueOpen02", title: "Current video")
        let oldIncognito = settings.incognitoModeEnabled
        let oldLandscape = settings.landscapeDetailsPanelVisible
        let oldLastLandscape = settings.landscapeDetailsPanelLastVisible
        let oldLastPortrait = settings.portraitDetailsPanelLastVisible
        let marker = URL.documentsDirectory.appendingPathComponent("drag-up-next")
        defer {
            try? FileManager.default.removeItem(at: marker)
            app.queueManager.clearQueue()
            player.stop()
            navigation.presenter.request = nil
            navigation.dismissPresentations()
            navigation.isPlayerExpanded = false
            // The expanded window hosts its own queue sheet. Tear it down
            // synchronously so the next hosted test can tap the main window.
            ExpandedPlayerWindowManager.shared.hide(animated: false)
            settings.incognitoModeEnabled = oldIncognito
            settings.landscapeDetailsPanelVisible = oldLandscape
            settings.landscapeDetailsPanelLastVisible = oldLastLandscape
            settings.portraitDetailsPanelLastVisible = oldLastPortrait
        }
        try #require(UIDevice.current.userInterfaceIdiom == .pad)
        settings.incognitoModeEnabled = true
        settings.landscapeDetailsPanelVisible = true
        settings.landscapeDetailsPanelLastVisible = true
        settings.portraitDetailsPanelLastVisible = true
        app.queueManager.clearQueue()
        player.openVideo(first, stream: stream)
        func fullscreen() -> Bool {
            navigation.isPlayerExpanded && navigation.hasAppliedPanelDefaultVisibility
                && !navigation.isPortraitPanelVisible && !settings.landscapeDetailsPanelVisible
                && (!navigation.isWideScreenLayoutActive || navigation.pinchPanscan == 1)
        }
        try await wait(for: "First video in the expanded full-screen player") {
            fullscreen() && player.state.currentVideo?.id == first.id && player.state.currentTime > 0.1
        }

        // A panel was opened and another video selected in the same player window.
        settings.landscapeDetailsPanelVisible = true
        player.openVideo(second, stream: stream)
        try await wait(for: "New video with the previous panel closed") {
            fullscreen() && player.state.currentVideo?.id == second.id && player.state.currentTime > 0.1
        }
        player.pause(saveProgress: false)
        let backend = try #require(player.currentBackend)
        settings.landscapeDetailsPanelVisible = true
        player.openVideo(second, stream: stream)
        try await wait(for: "Reopening the same video resumes in full screen") {
            fullscreen() && player.state.playbackState == .playing && player.currentBackend === backend
        }
        player.pause(saveProgress: false)

        let state = player.state
        let upcoming = ["First upcoming video", "Second upcoming video"].enumerated().map { index, title in
            Video.metadataUnavailable(for: "queueNext0\(index)", title: title)
        }
        for video in upcoming { state.addToQueue(video, stream: stream) }
        let original = state.queue
        let history = state.history.map(\.id)
        let position = state.currentTime
        navigation.presenter.present(.queue())
        // The AXe driver drags the second native reorder handle above the first.
        try JSONEncoder().encode(original.map(\.id)).write(to: marker, options: .atomic)
        try await wait(for: "Up Next drag changes the playing order", seconds: 65) {
            state.queue.map(\.id) == original.reversed().map(\.id)
        }
        try #require(state.currentVideo?.id == second.id)
        try #require(player.currentBackend === backend && state.playbackState == .paused)
        try #require(abs(state.currentTime - position) < 0.3)
        try #require(state.history.map(\.id) == history)
        try Data("verified".utf8).write(to: URL.documentsDirectory.appendingPathComponent("fullscreen-queue-verified"))
    }

    private static func wait(for action: String, seconds: Int = 35, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
        while !condition() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        try #require(condition(), "\(action)")
    }
}
#endif
