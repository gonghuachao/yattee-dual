// IPhoneLandscapeFillTests.swift
// YatteeTests
// Verify the actual video surface after rotating the expanded iPhone player.

#if os(iOS) && targetEnvironment(simulator)
import Foundation
import Testing
import UIKit
@testable import Yattee

private final class LandscapeFixture: NSObject {}

@MainActor
struct IPhoneLandscapeFillTests {
    @Test func rotationFillsTheScreenWithoutPinching() async throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        let app = AppEnvironment.shared
        let player = app.playerService
        let navigation = app.navigationCoordinator
        let scene = try #require(UIApplication.shared.foregroundWindowScene)
        let movie = try #require(Bundle(for: LandscapeFixture.self).url(forResource: "SeekColors", withExtension: "mp4"))
        let settings = app.settingsManager
        let oldAutoRotation = settings.rotateToMatchAspectRatio
        settings.rotateToMatchAspectRatio = false
        defer {
            settings.rotateToMatchAspectRatio = oldAutoRotation
            OrientationManager.shared.unlock()
            player.stop()
            navigation.isPlayerExpanded = false
            ExpandedPlayerWindowManager.shared.hide(animated: false)
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
        }
        player.openVideo(.metadataUnavailable(for: "phoneFill01", title: "Landscape fill"),
                         stream: Yattee.Stream(url: movie, format: "mp4"))
        try await wait("Expanded player is ready") {
            navigation.hasAppliedPanelDefaultVisibility && player.state.currentTime > 0
        }
        player.pause(saveProgress: false)
        let backend = try #require(player.currentBackend as? MPVBackend)
        for _ in 0..<2 {
            // Mirror the fullscreen control: iPhone locks to portrait by default.
            // UIKit refuses a landscape geometry request until the mask allows it.
            OrientationManager.shared.lock(to: .landscape)
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
            try await wait("Unpinched video covers the landscape window") {
                guard navigation.isWideScreenLayoutActive, navigation.pinchPanscan == 1,
                      let view = backend.playerView, let window = view.window else { return false }
                let bounds = window.bounds
                let frame = view.convert(view.bounds, to: window)
                return bounds.width > bounds.height && frame.insetBy(dx: -2, dy: -2).contains(bounds)
            }
            OrientationManager.shared.lock(to: .portrait)
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
            try await wait("Portrait restores fit") {
                !navigation.isWideScreenLayoutActive && navigation.pinchPanscan == 0
            }
        }
    }

    private func wait(_ message: String, for condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        let app = AppEnvironment.shared
        let view = (app.playerService.currentBackend as? MPVBackend)?.playerView
        let frame = view.map { $0.convert($0.bounds, to: $0.window) } ?? .zero
        let window = view?.window?.bounds ?? .zero
        let nav = app.navigationCoordinator
        try #require(condition(), "\(message); expanded=\(nav.isPlayerExpanded) wide=\(nav.isWideScreenLayoutActive) fill=\(nav.pinchPanscan) video=\(frame) window=\(window) time=\(app.playerService.state.currentTime)")
    }
}
#endif
