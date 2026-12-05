//
//  ShareViewController.swift
//  YatteeShareExtension
//
//  Handles shared URLs and opens them in Yattee.
//

import SwiftUI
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
                let rows = (page?["rows"] as? [[String: String]])?.prefix(300).compactMap { row -> SharedRecommendation? in
                    guard let id = row["id"], id.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil,
                          let title = row["title"], !title.isEmpty else { return nil }
                    return SharedRecommendation(id: id, title: String(title.prefix(140)),
                                                publishedText: row["publishedText"].map { String($0.prefix(64)) },
                                                viewLabel: row["viewLabel"].map { String($0.prefix(64)) })
                }
                DispatchQueue.main.async {
                    if let rows {
                        if rows.isEmpty { self?.showHomeHelp() }
                        else { self?.showRecommendations(rows) }
                    }
                    else if let sharedURL { self?.openInYattee(url: sharedURL) }
                    else if let self { self.handleURLAttachments() }
                }
            }
            return
        }
        handleURLAttachments()
    }

    private func sendRows(_ rows: [SharedRecommendation], host: String) {
        // Safari may expose two pages at once. Keep the URL handoff bounded for long titles.
        var encoded = try? JSONEncoder().encode(rows)
        if host == "recommended-home", (encoded?.count ?? 0) > 220_000 {
            encoded = try? JSONEncoder().encode(Array(rows.prefix(150)))
        }
        guard let data = encoded, data.count <= 220_000 else {
            showSelectionTooLarge()
            return
        }
        var components = URLComponents()
        components.scheme = "yattee-dual"
        components.host = host
        components.queryItems = [.init(name: "rows", value: String(decoding: data, as: UTF8.self))]
        guard let target = components.url else {
            showSelectionTooLarge()
            return
        }
        deliver(target, safariFallback: true)
    }

    private func showSelectionTooLarge() {
        let alert = UIAlertController(title: String(localized: "safari.selectForPlaylist"),
                                      message: String(localized: "safari.selectFewer"), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "safari.close"), style: .default))
        present(alert, animated: true)
    }

    private func showRecommendations(_ rows: [SharedRecommendation]) {
        let picker = SafariRecommendationPicker(rows: rows, cancel: { [weak self] in self?.close() },
            save: { [weak self] in self?.sendRows($0, host: "recommendation-playlist") },
            importHome: { [weak self] in self?.sendRows(rows, host: "recommended-home") })
        let host = UIHostingController(rootView: picker)
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        preferredContentSize = CGSize(width: 540, height: 620)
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

    private func showHomeHelp() {
        let alert = UIAlertController(title: String(localized: "safari.selectForPlaylist"),
                                      message: String(localized: "safari.waitForHome"), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "safari.close"), style: .default) { [weak self] _ in self?.close() })
        present(alert, animated: true)
    }

    private func openInYattee(url: URL) {
        if let host = url.host?.lowercased(), ["youtube.com", "www.youtube.com", "m.youtube.com"].contains(host),
           url.path.isEmpty || url.path == "/" {
            showHomeHelp()
            return
        }
        guard let encodedURL = url.absoluteString.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let yatteeURL = URL(string: "yattee-dual://open?url=\(encodedURL)") else {
            close()
            return
        }

        deliver(yatteeURL)
    }

    private func deliver(_ target: URL, safariFallback: Bool = false) {
        openURLViaApplication(target) { [weak self] opened in
            guard let self else { return }
            guard !opened, safariFallback else { close(); return }
            // Safari can refuse an app launch from the extension. Give the person
            // a normal link on their current page, keeping the chosen rows intact.
            let result = NSExtensionItem()
            let arguments = ["url": target.absoluteString, "label": String(localized: "safari.continueInApp")]
            let info = [NSExtensionJavaScriptFinalizeArgumentKey: arguments] as NSDictionary
            result.attachments = [NSItemProvider(item: info, typeIdentifier: UTType.propertyList.identifier)]
            extensionContext?.completeRequest(returningItems: [result])
        }
    }

    private func openURLViaApplication(_ url: URL, completion: @escaping @MainActor (Bool) -> Void) {
        let sharedSelector = NSSelectorFromString("sharedApplication")

        guard let appClass = NSClassFromString("UIApplication") as? NSObject.Type,
              appClass.responds(to: sharedSelector),
              let shared = appClass.perform(sharedSelector)?.takeUnretainedValue() else {
            completion(false)
            return
        }

        typealias OpenURLMethod = @convention(c) (AnyObject, Selector, URL, [UIApplication.OpenExternalURLOptionsKey: Any], ((Bool) -> Void)?) -> Void

        let openSelector = NSSelectorFromString("openURL:options:completionHandler:")
        guard shared.responds(to: openSelector) else { completion(false); return }

        let methodIMP = shared.method(for: openSelector)
        let method = unsafeBitCast(methodIMP, to: OpenURLMethod.self)
        method(shared, openSelector, url, [:]) { opened in
            Task { @MainActor in completion(opened) }
        }
    }

    private func close() {
        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }
}

private struct SharedRecommendation: Codable, Identifiable, Sendable {
    let id: String
    let title: String
    let publishedText: String?
    let viewLabel: String?
}

/// Safari supplies a snapshot when Share is tapped. Selection never navigates the web page.
private struct SafariRecommendationPicker: View {
    let rows: [SharedRecommendation]
    let cancel: () -> Void
    let save: ([SharedRecommendation]) -> Void
    let importHome: () -> Void
    @State private var picked: [SharedRecommendation] = []

    var body: some View {
        NavigationStack {
            List {
                Button(String(localized: "safari.importHome")) { importHome() }
                Section {
                    ForEach(rows) { row in
                        let index = picked.firstIndex { $0.id == row.id }
                        Button {
                            if let index { picked.remove(at: index) } else { picked.append(row) }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(verbatim: row.title).multilineTextAlignment(.leading)
                                    let facts = [row.publishedText, row.viewLabel].compactMap { $0 }
                                    if !facts.isEmpty {
                                        Text(verbatim: facts.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                Spacer()
                                if let index {
                                    Text(verbatim: String(index + 1)).monospacedDigit().foregroundStyle(.tint)
                                } else {
                                    Image(systemName: "circle").foregroundStyle(.secondary)
                                }
                            }.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(index == nil ? [] : .isSelected)
                    }
                }
            }
            .navigationTitle(Text("safari.selectForPlaylist"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "safari.cancel")) { cancel() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "safari.next")) { save(picked) }.disabled(picked.isEmpty)
                }
            }
        }
    }
}
