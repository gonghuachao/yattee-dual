//
//  YouTubeWebPlaybackButton.swift
//  Yattee
//
//  A visible first-party player for public videos when the native source fails.
//

#if os(iOS)
import SwiftUI
import WebKit

struct YouTubeWebPlaybackButton: View {
    let videoID: String
    @Environment(\.appEnvironment) private var environment
    @State private var presented = false
    @State private var status: String?

    var body: some View {
        Button {
            environment?.playerService.pause()
            status = nil
            presented = true
        } label: {
            Label(String(localized: "player.youtube.webFallback"), systemImage: "play.rectangle")
        }
        .fullScreenCover(isPresented: $presented) {
            NavigationStack {
                YouTubeWebPlayback(videoID: videoID, background: environment?.settingsManager.dualSubtitlePreferences.background ?? .perLine) { status = $0 }
                    .safeAreaInset(edge: .bottom) {
                        if let status { Text(status).font(.footnote).padding(8).frame(maxWidth: .infinity).background(.regularMaterial) }
                    }
                    .navigationTitle("YouTube")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button(String(localized: "common.done")) { presented = false } }
                    }
            }
        }
    }
}

private struct YouTubeWebPlayback: UIViewRepresentable {
    let videoID: String
    let background: BilingualSubtitleBackground

    let onStatus: (String) -> Void

    @MainActor final class Coordinator: NSObject, WKScriptMessageHandler {
        let onStatus: (String) -> Void
        init(_ onStatus: @escaping (String) -> Void) { self.onStatus = onStatus }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, ["www.youtube.com", "m.youtube.com", "youtube.com"].contains(message.frameInfo.securityOrigin.host),
                  let status = message.body as? String else { return }
            if status == "limited" { onStatus(String(localized: "captions.youtube.limited")) }
            if status == "unavailable" { onStatus(String(localized: "captions.youtube.unavailable")) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onStatus) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.userContentController.add(context.coordinator, name: "captionStatus")
        if let file = Bundle.main.url(forResource: "YouTubeWebCaptions", withExtension: "js"),
           let code = try? String(contentsOf: file, encoding: .utf8) {
            let styled = code.replacingOccurrences(of: "__YATTEE_BACKGROUND__", with: background.rawValue)
            configuration.userContentController.addUserScript(.init(source: styled, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        let view = WKWebView(frame: .zero, configuration: configuration)
        if let url = URL(string: "https://www.youtube.com/watch?v=" + videoID), YouTubeHomeVideo(url) != nil {
            view.load(.init(url: url))
        }
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}
    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "captionStatus")
        view.pauseAllMediaPlayback()
        view.stopLoading()
    }
}
#endif
