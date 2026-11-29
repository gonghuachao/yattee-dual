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
        let movie = try #require(Bundle(for: IPadPlayerFixture.self).url(forResource: "SeekColors", withExtension: "mp4"))
        let stream = Yattee.Stream(url: movie, format: "mp4")
        let first = Video.metadataUnavailable(for: "queueOpen01", title: "Opening video")
        let second = Video.metadataUnavailable(for: "queueOpen02", title: "Current video")
        let oldIncognito = settings.incognitoModeEnabled
        let oldLandscape = settings.landscapeDetailsPanelVisible
        let oldLastLandscape = settings.landscapeDetailsPanelLastVisible
        let oldLastPortrait = settings.portraitDetailsPanelLastVisible
        let marker = URL.documentsDirectory.appendingPathComponent("drag-up-next")
        let proof = URL.documentsDirectory.appendingPathComponent("fullscreen-queue-verified")
        if FileManager.default.fileExists(atPath: proof.path) { try FileManager.default.removeItem(at: proof) }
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
        let drag = try await queueDrag(first: original[0].id, second: original[1].id)
        print("Queue grip: \(drag.grip), screen drag (\(drag.x), \(drag.fromY)) → (\(drag.x), \(drag.toY))")
        try JSONEncoder().encode(drag).write(to: marker, options: .atomic)
        try await wait(for: "Up Next drag changes the playing order", seconds: 160) {
            state.queue.map(\.id) == original.reversed().map(\.id)
        }
        try #require(state.currentVideo?.id == second.id)
        try #require(player.currentBackend === backend && state.playbackState == .paused)
        try #require(abs(state.currentTime - position) < 0.3)
        try #require(state.history.map(\.id) == history)
        try Data("verified".utf8).write(to: proof, options: .atomic)
    }

    private struct Drag: Codable, Equatable {
        let x: Int
        let fromY: Int
        let toY: Int
        let grip: String
    }

    /// Wait for sheet presentation and the queue list's initial scroll to settle.
    private static func queueDrag(first: String, second: String) async throws -> Drag {
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        var previous: Drag?
        repeat {
            if let current = measureDrag(first: first, second: second) {
                if current == previous { return current }
                previous = current
            } else {
                previous = nil
            }
            try await Task.sleep(for: .milliseconds(500))
        } while ContinuousClock.now < deadline
        throw NSError(domain: "IPadPlayerAcceptance", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "Two visible Up Next cells never stabilized in the presented queue"
        ])
    }

    /// Find the exact two SwiftUI rows and their enclosing UIKit list cells.
    /// Coordinates include the iPad sheet's origin in the expanded player's window.
    private static func measureDrag(first: String, second: String) -> Drag? {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).filter { !$0.isHidden }.sorted { $0.windowLevel.rawValue > $1.windowLevel.rawValue }
        for window in windows {
            // The queue is a presented sheet. Starting there excludes any reused
            // queue pages behind it in the player or the home window.
            guard let root = window.rootViewController else { continue }
            var controller = root
            while let presented = controller.presentedViewController { controller = presented }
            guard let host = controller.viewIfLoaded else { continue }
            let views = descendants(of: host)
            guard let firstAnchor = views.first(where: { $0.accessibilityIdentifier == "queue.layout." + first }),
                  let secondAnchor = views.first(where: { $0.accessibilityIdentifier == "queue.layout." + second })
            else { continue }
            let firstCell = listCell(of: firstAnchor) ?? firstAnchor
            let secondCell = listCell(of: secondAnchor) ?? secondAnchor
            guard firstCell !== secondCell else { continue }

            let coordinates = window.screen.coordinateSpace
            let firstFrame = firstCell.convert(firstCell.bounds, to: coordinates)
            let secondFrame = secondCell.convert(secondCell.bounds, to: coordinates)
            guard firstFrame.height > 15, secondFrame.height > 15,
                  secondFrame.midY > firstFrame.midY + 10 else { continue }
            let grip = descendants(of: secondCell).first { view in
                let name = String(describing: type(of: view)).lowercased()
                return !view.isHidden && view.alpha > 0.01 && view.bounds.width > 0
                    && view.bounds.width < secondFrame.width / 2 && name.contains("reorder")
            }
            // When UIKit draws the reorder accessory directly, its standard
            // trailing slot is inside the measured cell, beyond the row content.
            let content = secondAnchor.convert(secondAnchor.bounds, to: coordinates)
            let gap = secondFrame.maxX - content.maxX
            let accessoryX: CGFloat
            if secondCell === secondAnchor {
                accessoryX = content.maxX + 20
            } else {
                accessoryX = (28...90).contains(gap) ? content.maxX + gap / 2 : secondFrame.maxX - 22
            }
            let gripFrame = grip.map { $0.convert($0.bounds, to: coordinates) }
            let x = gripFrame?.midX ?? accessoryX
            let y = gripFrame?.midY ?? secondFrame.midY
            let targetY = firstFrame.midY - min(8, firstFrame.height / 4)
            func hits(_ cell: UIView, y: CGFloat) -> Bool {
                let point = window.convert(CGPoint(x: x, y: y), from: coordinates)
                guard let hit = window.hitTest(point, with: nil) else { return false }
                return cell === firstAnchor || cell === secondAnchor || hit.isDescendant(of: cell)
            }
            guard hits(secondCell, y: y), hits(firstCell, y: targetY) else { continue }
            return Drag(x: Int(x.rounded()), fromY: Int(y.rounded()), toY: Int(targetY.rounded()),
                        grip: grip.map { String(describing: type(of: $0)) } ?? "trailing cell accessory")
        }
        return nil
    }

    private static func listCell(of anchor: UIView) -> UIView? {
        var ancestor = anchor.superview
        while let view = ancestor {
            if view is UICollectionViewCell || view is UITableViewCell { return view }
            ancestor = view.superview
        }
        return nil
    }

    private static func descendants(of root: UIView) -> [UIView] {
        [root] + root.subviews.flatMap { descendants(of: $0) }
    }

    private static func wait(for action: String, seconds: Int = 35, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
        while !condition() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        if !condition() {
            let app = AppEnvironment.shared
            let state = app.playerService.state
            let nav = app.navigationCoordinator
            print("Queue check: \(action); id=\(state.currentVideo?.id.videoID ?? "nil") time=\(state.currentTime) playback=\(state.playbackState) error=\(state.errorMessage ?? "none")")
            print("Queue layout: expanded=\(nav.isPlayerExpanded) defaults=\(nav.hasAppliedPanelDefaultVisibility) portraitPanel=\(nav.isPortraitPanelVisible) landscapePanel=\(app.settingsManager.landscapeDetailsPanelVisible) wide=\(nav.isWideScreenLayoutActive) panscan=\(nav.pinchPanscan)")
        }
        try #require(condition(), "\(action)")
    }
}
#endif
