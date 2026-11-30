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
    private static let reader = Bundle.main.url(forResource: "SignedInRecommendations", withExtension: "js")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }

    private func openHome() {
        web.load(URLRequest(url: URL(string: "https://www.youtube.com/")!))
    }

    func fetch(interactive: Bool) async -> Data? {
        openHome()
        return await collect(interactive: interactive)
    }

    func collect(interactive: Bool) async -> Data? {
        guard let rows = await read(upTo: 28, excluding: [], interactive: interactive), !rows.isEmpty else { return nil }
        return try? JSONEncoder().encode(rows)
    }

    /// Retain the page and its scroll position across batches. After an app restart
    /// the cached IDs still allow the first request to skip already imported cards.
    func nextPage(excluding ids: Set<String>) async -> [YouTubeRecommendation]? {
        if web.url == nil { openHome() }
        return await read(upTo: YouTubeRecommendation.pageSize, excluding: ids, interactive: false)
    }

    private func read(upTo limit: Int, excluding ids: Set<String>, interactive: Bool) async -> [YouTubeRecommendation]? {
        guard let reader = Self.reader else { return nil }
        var seen = ids
        var rows: [YouTubeRecommendation] = []
        var readHome = false
        let timeout = ContinuousClock.now.advanced(by: .seconds(interactive ? 600 : 30))
        var deadline = interactive ? timeout : ContinuousClock.now.advanced(by: .seconds(12))
        while !Task.isCancelled, ContinuousClock.now < deadline {
            let result = try? await web.callAsyncJavaScript(
                "return " + reader, arguments: ["excludedIDs": Array(seen), "pageSize": limit - rows.count],
                in: nil, contentWorld: .page
            ) as? String
            if result == "signed-out" {
                if !interactive || readHome { return nil }
            } else if let result {
                readHome = true
                let batch = YouTubeRecommendation.decode(Data(result.utf8))
                for row in batch where seen.insert(row.id).inserted { rows.append(row) }
                if rows.count == limit { return rows }
                if !batch.isEmpty {
                    deadline = min(timeout, ContinuousClock.now.advanced(by: .seconds(6)))
                }
                if !interactive {
                    _ = try? await web.evaluateJavaScript("""
                        (function () {
                            const continuation = document.querySelector('ytd-continuation-item-renderer, ytm-continuation-item-renderer');
                            if (continuation && continuation.getClientRects().length) {
                                continuation.scrollIntoView({block: 'center'});
                            } else {
                                window.scrollBy(0, Math.max(600, window.innerHeight));
                            }
                        })()
                        """)
                }
            }
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return nil }
        }
        guard !Task.isCancelled, readHome else { return nil }
        return rows
    }
}

struct YouTubeHomeAccountPage: UIViewRepresentable {
    let feed: YouTubeHomeFeed
    func makeUIView(context: Context) -> WKWebView { feed.web }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
#endif
