//
//  ShareViewController.swift
//  YatteeShareExtension
//
//  Handles shared URLs and opens them in Yattee.
//

import UIKit
import UniformTypeIdentifiers

class ShareViewController: UIViewController {

    private var didStart = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !didStart else { return }
        didStart = true
        handleSharedItems()
    }

    private func handleSharedItems() {
        guard let extensionItems = extensionContext?.inputItems as? [NSExtensionItem] else {
            close()
            return
        }

        let attachments = extensionItems.flatMap { $0.attachments ?? [] }
        if let provider = attachments.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.propertyList.identifier) }) {
            provider.loadItem(forTypeIdentifier: UTType.propertyList.identifier, options: nil) { [weak self] item, _ in
                let page = (item as? [String: Any])?[NSExtensionJavaScriptPreprocessingResultsKey] as? [String: Any]
                let sharedURL = (page?["url"] as? String).flatMap(URL.init(string:))
                var homeURL: URL?
                if let rows = page?["rows"] as? [[String: String]], rows.count <= 28,
                   let data = try? JSONSerialization.data(withJSONObject: rows), data.count <= 64000 {
                    var components = URLComponents()
                    components.scheme = "yattee-dual"
                    components.host = "recommended-home"
                    components.queryItems = [.init(name: "rows", value: String(decoding: data, as: UTF8.self))]
                    homeURL = components.url
                }
                let destination = homeURL
                DispatchQueue.main.async {
                    if let destination { self?.deliver(destination) }
                    else if let sharedURL { self?.openInYattee(url: sharedURL) }
                    else if let self { self.handleURLAttachments() }
                }
            }
            return
        }
        handleURLAttachments()
    }

    private func handleURLAttachments() {
        guard let extensionItems = extensionContext?.inputItems as? [NSExtensionItem] else { close(); return }
        for extensionItem in extensionItems {
            guard let attachments = extensionItem.attachments else { continue }

            for attachment in attachments {
                // Try to get URL first
                if attachment.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    attachment.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { [weak self] item, _ in
                        DispatchQueue.main.async {
                            if let url = item as? URL {
                                self?.openInYattee(url: url)
                            } else {
                                self?.close()
                            }
                        }
                    }
                    return
                }

                // Try plain text (might contain a URL)
                if attachment.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    attachment.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { [weak self] item, _ in
                        DispatchQueue.main.async {
                            if let text = item as? String, let url = self?.extractURL(from: text) {
                                self?.openInYattee(url: url)
                            } else {
                                self?.close()
                            }
                        }
                    }
                    return
                }
            }
        }

        close()
    }

    private func extractURL(from text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed),
           url.scheme == "http" || url.scheme == "https" {
            return url
        }

        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let range = NSRange(text.startIndex..., in: text)
        if let match = detector?.firstMatch(in: text, options: [], range: range),
           let url = match.url {
            return url
        }

        return nil
    }

    private func openInYattee(url: URL) {
        guard let encodedURL = url.absoluteString.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let yatteeURL = URL(string: "yattee-dual://open?url=\(encodedURL)") else {
            close()
            return
        }

        deliver(yatteeURL)
    }

    private func deliver(_ target: URL) {
        openURLViaApplication(target)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.close()
        }
    }

    private func openURLViaApplication(_ url: URL) {
        let sharedSelector = NSSelectorFromString("sharedApplication")

        guard let appClass = NSClassFromString("UIApplication") as? NSObject.Type,
              appClass.responds(to: sharedSelector),
              let shared = appClass.perform(sharedSelector)?.takeUnretainedValue() else {
            return
        }

        typealias OpenURLMethod = @convention(c) (AnyObject, Selector, URL, [UIApplication.OpenExternalURLOptionsKey: Any], ((Bool) -> Void)?) -> Void

        let openSelector = NSSelectorFromString("openURL:options:completionHandler:")
        guard shared.responds(to: openSelector) else { return }

        let methodIMP = shared.method(for: openSelector)
        let method = unsafeBitCast(methodIMP, to: OpenURLMethod.self)
        method(shared, openSelector, url, [:], nil)
    }

    private func close() {
        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }
}
