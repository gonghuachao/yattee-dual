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

    // A detached WKWebView can return the initial grid while never firing the
    // intersection events that ask YouTube for the rest of Home.
    private var readerHost: UIView?
    private var readers = 0

    private func attachReaderIfNeeded() {
        readers += 1
        guard web.superview == nil,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                  .first(where: { $0.activationState == .foregroundActive }),
              let window = scene.keyWindow else { return }
        let host = UIView(frame: window.bounds)
        host.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.accessibilityElementsHidden = true
        host.isUserInteractionEnabled = false
        web.frame = host.bounds
        web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.addSubview(web)
        window.insertSubview(host, at: 0)
        readerHost = host
    }

    private func releaseReader() {
        readers -= 1
        if readers == 0, let host = readerHost {
            if web.superview === host { web.removeFromSuperview() }
            host.removeFromSuperview()
            readerHost = nil
        }
    }

    private func openHome() {
        web.load(URLRequest(url: URL(string: "https://www.youtube.com/")!))
    }

    func fetch(interactive: Bool, excluding ids: Set<String> = [], watched: (Set<String>) -> Set<String> = { _ in [] }) async -> Data? {
        openHome()
        return await collect(interactive: interactive, excluding: ids, watched: watched)
    }

    func collect(interactive: Bool, excluding ids: Set<String> = [], watched: (Set<String>) -> Set<String> = { _ in [] }) async -> Data? {
        let page = await read(excluding: ids, interactive: interactive, watched: watched)
        guard case let .added(rows) = page else { return nil }
        return try? JSONEncoder().encode(rows)
    }

    enum Page {
        case added([YouTubeRecommendation]), duplicates, timedOut, unavailable
    }

    func nextPage(excluding ids: Set<String>, continueLoading: @MainActor () -> Bool = { true }, watched: (Set<String>) -> Set<String> = { _ in [] }, onBatch: ([YouTubeRecommendation]) -> Void = { _ in }) async -> Page {
        if web.url == nil { openHome() }
        return await read(excluding: ids, interactive: false, continueLoading: continueLoading, watched: watched, onBatch: onBatch)
    }

    private func read(excluding ids: Set<String>, interactive: Bool, continueLoading: @MainActor () -> Bool = { true }, watched: (Set<String>) -> Set<String> = { _ in [] }, onBatch: ([YouTubeRecommendation]) -> Void = { _ in }) async -> Page {
        guard let reader = Self.reader else { return .unavailable }
        if !interactive { attachReaderIfNeeded() }
        defer { if !interactive { releaseReader() } }
        let limit = YouTubeRecommendation.pageSize
        var seen = ids
        var rows: [YouTubeRecommendation] = []
        var readHome = false
        var duplicates = false
        var pending = false
        // Allow time for sign-in, then bound the actual continuation collection separately.
        var timeout = ContinuousClock.now.advanced(by: .seconds(interactive ? 600 : 90))
        var idleDeadline = timeout
        while !Task.isCancelled, continueLoading(), ContinuousClock.now < timeout {
            let value = try? await web.callAsyncJavaScript(
                "return " + reader, arguments: ["excludedIDs": Array(seen), "pageSize": limit - rows.count,
                                                "scrollForward": true],
                in: nil, contentWorld: .page
            )
            guard !Task.isCancelled, continueLoading() else { return .unavailable }
            if value as? String == "signed-out" {
                if !interactive || readHome { return .unavailable }
            } else if let status = value as? [String: Any], let json = status["rows"] as? String {
                let batch = YouTubeRecommendation.decode(Data(json.utf8))
                let wasPending = pending
                pending = status["pending"] as? Bool == true
                duplicates = status["duplicates"] as? Bool == true
                if interactive && !readHome { timeout = ContinuousClock.now.advanced(by: .seconds(90)) }
                if !readHome || !batch.isEmpty || (pending && !wasPending) {
                    // A mounted continuation can be slow or stay mounted forever.
                    idleDeadline = ContinuousClock.now.advanced(by: .seconds(pending ? 30 : 15))
                }
                readHome = true
                let watchedIDs = batch.isEmpty ? Set<String>() : watched(Set(batch.map(\.id)))
                let fresh = batch.filter { seen.insert($0.id).inserted && !watchedIDs.contains($0.id) }
                if !fresh.isEmpty {
                    rows.append(contentsOf: fresh)
                    onBatch(fresh)
                }
                if rows.count == limit { break }
            }
            if ContinuousClock.now >= idleDeadline { break }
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
