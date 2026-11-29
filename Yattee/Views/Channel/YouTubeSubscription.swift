//
//  YouTubeSubscription.swift
//  Yattee
//
// Opens the channel's own subscription control in a system-managed browser.
import Foundation

extension ChannelID {
    var youTubeSubscriptionURL: URL? {
        guard case .global(let provider) = source, provider == ContentSource.youtubeProvider else { return nil }
        let path: String
        if channelID.utf8.count == 24, channelID.range(of: #"^UC[A-Za-z0-9_-]{22}$"#, options: .regularExpression) != nil {
            path = "/channel/" + channelID
        } else if channelID.first == "@", (2...101).contains(channelID.count),
                  channelID.dropFirst().allSatisfy({ $0.isLetter || $0.isNumber || "._-·".contains($0) }) {
            path = "/" + channelID
        } else {
            return nil
        }
        var url = URLComponents()
        url.scheme = "https"
        url.host = "www.youtube.com"
        url.path = path
        url.queryItems = [URLQueryItem(name: "sub_confirmation", value: "1")]
        return url.url
    }
}

#if os(iOS)
import SafariServices
import SwiftUI

struct YouTubeSubscriptionConfirmation: UIViewControllerRepresentable {
    let url: URL
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator { Coordinator(close: { dismiss() }) }

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let browser = SFSafariViewController(url: url)
        browser.delegate = context.coordinator
        browser.dismissButtonStyle = .done
        return browser
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}

    @MainActor final class Coordinator: NSObject, SFSafariViewControllerDelegate {
        let close: () -> Void
        init(close: @escaping () -> Void) { self.close = close }
        func safariViewControllerDidFinish(_ controller: SFSafariViewController) { close() }
    }
}
#endif
