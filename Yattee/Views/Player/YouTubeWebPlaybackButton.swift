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

    var body: some View {
        Button {
            environment?.playerService.pause()
            presented = true
        } label: {
            Label(String(localized: "player.youtube.webFallback"), systemImage: "play.rectangle")
        }
        .fullScreenCover(isPresented: $presented) {
            NavigationStack {
                YouTubeWebPlayback(videoID: videoID)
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

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        if let file = Bundle.main.url(forResource: "YouTubeWebCaptions", withExtension: "js"),
           let code = try? String(contentsOf: file, encoding: .utf8) {
            configuration.userContentController.addUserScript(.init(source: code, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        let view = WKWebView(frame: .zero, configuration: configuration)
        if let url = URL(string: "https://www.youtube.com/watch?v=" + videoID), YouTubeHomeVideo(url) != nil {
            view.load(.init(url: url))
        }
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}
    static func dismantleUIView(_ view: WKWebView, coordinator: ()) {
        view.pauseAllMediaPlayback()
        view.stopLoading()
    }
}
#endif
