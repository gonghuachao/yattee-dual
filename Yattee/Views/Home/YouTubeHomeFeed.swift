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
        web.load(URLRequest(url: URL(string: "https://www.youtube.com/")!))
        return await collect(interactive: interactive)
    }

    func collect(interactive: Bool) async -> Data? {
        guard let script = Bundle.main.url(forResource: "SignedInRecommendations", withExtension: "js"),
              let js = try? String(contentsOf: script, encoding: .utf8) else { return nil }
        defer { web.stopLoading() }
        var rows: [YouTubeRecommendation] = []
        var seen = Set<String>()
        var deadline = ContinuousClock.now.advanced(by: .seconds(interactive ? 600 : 12))
        while !Task.isCancelled, ContinuousClock.now < deadline {
            if let result = try? await web.evaluateJavaScript(js) as? String {
                if result == "signed-out" {
                    if !interactive || !rows.isEmpty { return nil }
                } else {
                    let batch = YouTubeRecommendation.decode(Data(result.utf8))
                    if rows.isEmpty, !batch.isEmpty {
                        deadline = min(deadline, ContinuousClock.now.advanced(by: .seconds(6)))
                    }
                    for row in batch where seen.insert(row.id).inserted {
                        rows.append(row)
                        if rows.count == 28 { return try? JSONEncoder().encode(rows) }
                    }
                    // Advance the detached Home view to trigger YouTube's lazy loading.
                    if !interactive, !batch.isEmpty {
                        _ = try? await web.evaluateJavaScript("window.scrollBy(0, Math.max(600, window.innerHeight))")
                    }
                }
            }
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return nil }
        }
        guard !Task.isCancelled, !rows.isEmpty else { return nil }
        return try? JSONEncoder().encode(rows)
    }
}

struct YouTubeHomeAccountPage: UIViewRepresentable {
    let feed: YouTubeHomeFeed
    func makeUIView(context: Context) -> WKWebView { feed.web }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
#endif
