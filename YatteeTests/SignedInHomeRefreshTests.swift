// SignedInHomeRefreshTests.swift
// YatteeTests
// Exercise the app's recommendation reader in WebKit as YouTube mounts its cards.
#if os(iOS)
import Foundation
import WebKit
import Testing
@testable import Yattee

@MainActor
struct SignedInHomeRefreshTests {
    @Test func refreshAfterReturningFromPlaybackKeepsTheFullPage() async throws {
        let domain = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = YouTubeRecommendationStore(defaults: defaults)
        let feed = YouTubeHomeFeed()
        // Only two cards are initially in the DOM. The remaining cards replace them
        // when the background reader scrolls, as on a virtualized recommendation page.
        feed.web.loadHTMLString("""
            <meta name="viewport" content="width=device-width">
            <main></main><div style="height:5000px"></div><script>
            window.ytcfg = { get: () => true };
            function show(first,last) {
                document.querySelector('main').innerHTML = '';
                for(let i=first;i<last;i++) {
                    const a = document.createElement('a');
                    a.href = '/watch?v=' + String(i).padStart(11,'0');
                    a.textContent = 'Video ' + i;
                    document.querySelector('main').appendChild(a);
                }
            }
            show(0,2); window.addEventListener('scroll', () => show(2,28), {once:true});
            </script>
            """, baseURL: URL(string: "https://www.youtube.com/"))
        let first = await feed.collect(interactive: false)
        let data = try #require(first)
        #expect(store.refresh(with: data))
        let saved = store.rows
        try #require(saved.count == 28)
        let partial = try JSONEncoder().encode(Array(saved.prefix(2)))
        for _ in 0..<3 {
            #expect(!store.refresh(with: partial))
            #expect(store.rows == saved)
        }
        #expect(YouTubeRecommendationStore(defaults: defaults).rows == saved)
        let replacement = Array(saved.reversed())
        #expect(store.refresh(with: try JSONEncoder().encode(replacement)))
        #expect(store.rows == replacement)
    }
}
#endif
