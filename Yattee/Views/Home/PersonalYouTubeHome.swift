//
//  PersonalYouTubeHome.swift
//  Yattee
//
//  Presents YouTube's own Home feed on iPad. Safari Services owns the session.
//

#if os(iOS)
import SafariServices
import SwiftUI

struct PersonalYouTubeHome: UIViewControllerRepresentable {
    let close: () -> Void
    let play: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let configuration = SFSafariViewController.Configuration()
        if let plugins = Bundle.main.builtInPlugInsURL,
           let identifier = Bundle(url: plugins.appendingPathComponent("YatteeShareExtension.appex"))?.bundleIdentifier,
           let icon = UIImage(systemName: "play.rectangle.fill") {
            configuration.activityButton = .init(templateImage: icon, extensionIdentifier: identifier)
        }
        let controller = SFSafariViewController(url: URL(string: "https://www.youtube.com/")!, configuration: configuration)
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {
        context.coordinator.home = self
    }

    @MainActor final class Coordinator: NSObject, SFSafariViewControllerDelegate {
        var home: PersonalYouTubeHome

        init(_ home: PersonalYouTubeHome) { self.home = home }

        func safariViewControllerDidFinish(_ controller: SFSafariViewController) { home.close() }

        func safariViewController(_ controller: SFSafariViewController, activityItemsFor url: URL, title: String?) -> [UIActivity] {
            guard YouTubeHomeVideo(url) != nil else { return [] }
            return [PlayActivity { [weak self] in self?.home.play(url) }]
        }
    }

    @MainActor private final class PlayActivity: UIActivity {
        let play: () -> Void

        init(play: @escaping () -> Void) { self.play = play }

        override var activityType: UIActivity.ActivityType? { .init("yattee.dual.play") }
        override var activityTitle: String? { String(localized: "home.youtube.play") }
        override var activityImage: UIImage? { UIImage(systemName: "play.rectangle.fill") }
        override func canPerform(withActivityItems activityItems: [Any]) -> Bool { true }

        override func perform() {
            activityDidFinish(true)
            play()
        }
    }
}

struct PersonalYouTubeHomeModifier: ViewModifier {
    @Environment(\.appEnvironment) private var environment
    @State private var pendingQueue: RecommendationQueue?
    func body(content: Content) -> some View {
        if UIDevice.current.userInterfaceIdiom == .pad, let environment {
            @Bindable var navigation = environment.navigationCoordinator
            content
                .alert(String(localized: "home.youtube.emptyImport"), isPresented: $navigation.personalHomeImportEmpty) {
                    Button(String(localized: "common.ok")) {}
                }
                .fullScreenCover(isPresented: $navigation.personalHomePresented, onDismiss: {
                    if let queue = pendingQueue {
                        pendingQueue = nil
                        queue.start(in: environment)
                        return
                    }
                    guard let action = navigation.personalHomePlayback else { return }
                    navigation.personalHomePlayback = nil
                    if case .play(let url, let time) = action {
                        navigation.openYouTubeRecommendation(url, in: environment, startTime: time)
                    }
                }) {
                    PersonalYouTubeHome(close: { navigation.personalHomePresented = false },
                                        play: { _ = navigation.playFromPersonalHome($0) })
                        .ignoresSafeArea()
                        .sheet(item: $navigation.safariPlaylistDraft, onDismiss: {
                            if pendingQueue != nil { navigation.personalHomePresented = false }
                        }) { draft in
                            RecommendationPlaylistEditor(app: environment, videos: draft.rows.map(\.video), returnToFeed: true) { pendingQueue = $0 }
                        }
                }
        } else {
            content
        }
    }
}
#endif
