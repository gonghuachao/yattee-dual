//
//  YouTubeHomeFeed.swift
//  Yattee
//
//  Read visible recommendations from the signed-in first-party Home page.
//

#if os(iOS)
import SwiftUI
import WebKit

@MainActor
final class YouTubeHomeFeed {
    let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 820, height: 900))
    func fetch(interactive: Bool) async -> Data? {
        guard let script = Bundle.main.url(forResource: "SignedInRecommendations", withExtension: "js"),
              let js = try? String(contentsOf: script, encoding: .utf8) else { return nil }
        web.load(URLRequest(url: URL(string: "https://www.youtube.com/")!))
        defer { web.stopLoading() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(interactive ? 600 : 12))
        while !Task.isCancelled, ContinuousClock.now < deadline {
            if let result = try? await web.evaluateJavaScript(js) as? String {
                if !interactive, result == "signed-out" { return nil }
                let data = Data(result.utf8)
                if !YouTubeRecommendation.decode(data).isEmpty { return data }
            }
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return nil }
        }
        return nil
    }
}

struct YouTubeHomeAccountPage: UIViewRepresentable {
    let feed: YouTubeHomeFeed
    func makeUIView(context: Context) -> WKWebView { feed.web }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
#endif
