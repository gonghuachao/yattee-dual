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
        let page = await read(upTo: 28, excluding: [], interactive: interactive)
        guard case let .added(rows) = page else { return nil }
        return try? JSONEncoder().encode(rows)
    }

    enum Page {
        case added([YouTubeRecommendation]), duplicates, timedOut, unavailable
    }

    func nextPage(excluding ids: Set<String>, continueLoading: @MainActor () -> Bool = { true }, watched: (Set<String>) -> Set<String> = { _ in [] }) async -> Page {
        if web.url == nil { openHome() }
        return await read(upTo: YouTubeRecommendation.pageSize, excluding: ids, interactive: false, continueLoading: continueLoading, watched: watched)
    }

    private func read(upTo limit: Int, excluding ids: Set<String>, interactive: Bool, continueLoading: @MainActor () -> Bool = { true }, watched: (Set<String>) -> Set<String> = { _ in [] }) async -> Page {
        guard let reader = Self.reader else { return .unavailable }
        var seen = ids
        var rows: [YouTubeRecommendation] = []
        var readHome = false
        var duplicates = false
        var pending = false
        let timeout = ContinuousClock.now.advanced(by: .seconds(interactive ? 600 : 45))
        var idleDeadline = timeout
        while !Task.isCancelled, continueLoading(), ContinuousClock.now < timeout {
            let value = try? await web.callAsyncJavaScript(
                "return " + reader, arguments: ["excludedIDs": Array(seen), "pageSize": limit - rows.count,
                                                "scrollForward": !interactive],
                in: nil, contentWorld: .page
            )
            if value as? String == "signed-out" {
                if !interactive || readHome { return .unavailable }
            } else if let status = value as? [String: Any], let json = status["rows"] as? String {
                let batch = YouTubeRecommendation.decode(Data(json.utf8))
                pending = status["pending"] as? Bool == true
                duplicates = status["duplicates"] as? Bool == true
                if !interactive && (!readHome || !batch.isEmpty || pending) {
                    idleDeadline = ContinuousClock.now.advanced(by: .seconds(15))
                } else if interactive && !batch.isEmpty {
                    idleDeadline = ContinuousClock.now.advanced(by: .seconds(6))
                }
                readHome = true
                let watchedIDs = batch.isEmpty ? Set<String>() : watched(Set(batch.map(\.id)))
                for row in batch where seen.insert(row.id).inserted {
                    if !watchedIDs.contains(row.id) { rows.append(row) }
                }
                if rows.count == limit || ContinuousClock.now >= idleDeadline { break }
            }
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return .unavailable }
        }
        guard !Task.isCancelled else { return .unavailable }
        if !rows.isEmpty { return .added(rows) }
        if readHome, duplicates, !pending { return .duplicates }
        return .timedOut
    }
}

struct YouTubeHomeAccountPage: UIViewRepresentable {
    let feed: YouTubeHomeFeed
    func makeUIView(context: Context) -> WKWebView { feed.web }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
#endif
