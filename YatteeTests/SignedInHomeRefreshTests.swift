// SignedInHomeRefreshTests.swift
// YatteeTests
// Exercise the app's recommendation reader in WebKit as YouTube mounts its cards.
#if os(iOS)
import Foundation
import WebKit
import SwiftUI
import Testing
@testable import Yattee

@MainActor
struct SignedInHomeRefreshTests {
    @Test func regularWidthHomeStartsWithSidebarHidden() async throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let suite = "HomeLayout." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "openPersonalYouTubeHomeOnLaunch")
        let app = AppEnvironment(settingsManager: SettingsManager(defaults: defaults),
                                 instancesManager: InstancesManager(defaults: defaults), dataManager: try DataManager(inMemory: true),
                                 navigationCoordinator: NavigationCoordinator(defaults: defaults))
        let host = UIHostingController(rootView: UnifiedTabView(router: app.navigationCoordinator.router)
            .appEnvironment(app).environment(app.settingsManager).defaultAppStorage(defaults))
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKey() }

        func splitView(in controller: UIViewController) -> UISplitViewController? {
            if let split = controller as? UISplitViewController { return split }
            for child in controller.children {
                if let split = splitView(in: child) { return split }
            }
            return nil
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while splitView(in: host)?.displayMode != .secondaryOnly && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        let split = try #require(splitView(in: host))
        #expect(split.displayMode == .secondaryOnly)
    }

    @Test func importedVideoCardFactsSurviveSavingAndLegacyRowsRemainPlayable() throws {
        let data = Data(#"[{"id":"a_B-c9d8e7F","title":"Coffee","publishedText":"12 天前","viewLabel":"1.2万次观看"},{"id":"b_B-c9d8e7F","title":"Older import"}]"#.utf8)
        let rows = YouTubeRecommendation.decode(data)
        try #require(rows.count == 2)
        let video = rows[0].video
        let expected = "12 天前 · 1.2万次观看"
        #expect(video.cardMetadata == expected)
        #expect(LocalPlaylistItem.from(video: video, sortOrder: 0).toVideo().cardMetadata == expected)
        #expect(WatchEntry.from(video: video).toVideo().cardMetadata == expected)
        #expect(Bookmark.from(video: video).toVideo().cardMetadata == expected)
        #expect(rows[1].video.cardMetadata == nil)
        #expect(Video.metadataUnavailable(for: video.id.videoID, title: video.title, viewLabel: "12K views").cardMetadata == "12K views")
    }

    @Test func repeatedHomeCanReadBeyondExistingAndWatchedVideos() async throws {
        let feed = YouTubeHomeFeed()
        let ids = (0..<330).map { String(format: "%011d", $0) }
        let cards = ids.map { "<a href='/watch?v=\($0)'>Video \($0)</a>" }.joined()
        feed.web.loadHTMLString("<script>window.ytcfg={get:()=>true}</script>" + cards, baseURL: URL(string: "https://www.youtube.com/"))
        let watched = Set(ids[10..<20] + ids[170..<180])
        let data = await feed.collect(interactive: true, excluding: Set(ids.prefix(10)), watched: { $0.intersection(watched) })
        let first = YouTubeRecommendation.decode(try #require(data))
        #expect(first.map(\.id) == Array(ids[20..<170]))
        let page = await feed.nextPage(excluding: Set(ids.prefix(170)), watched: { $0.intersection(watched) })
        guard case let .added(rows) = page else { Issue.record("Expected unseen recommendations"); return }
        #expect(rows.map(\.id) == Array(ids[180..<330]))
    }

    @Test func directHomeCardHasASourceWithoutAccountSetup() throws {
        let domain = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let instances = InstancesManager(defaults: defaults)
        let app = AppEnvironment(settingsManager: SettingsManager(defaults: defaults), instancesManager: instances,
                                 dataManager: try DataManager(inMemory: true), navigationCoordinator: NavigationCoordinator(defaults: defaults))
        let video = Video.metadataPlaceholder(for: "dQw4w9WgXcQ")
        app.playerService.state.setCurrentVideo(video, stream: nil)
        app.playerService.state.setPlaybackState(.playing)
        #expect(instances.instance(for: video) == nil)
        app.navigationCoordinator.openYouTubeRecommendation(try #require(URL(string: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")), in: app)
        #expect(instances.instance(for: video)?.url == TopicRecommendations.publicInstance.url)
    }

    @Test func safariRefreshMovesOnlyUnseenCardsToTheFront() throws {
        let domain = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = YouTubeRecommendationStore(defaults: defaults)
        let rows = (0..<155).map { YouTubeRecommendation(id: String(format: "%011d", $0), title: "Sample") }
        _ = store.replace(with: try JSONEncoder().encode(Array(rows.prefix(152))), fromSafari: true)
        store.requestSafariPage(prepend: true)
        #expect(store.rows == Array(rows[150..<152]) + Array(rows.prefix(150)))
        store.requestSafariPage(prepend: true)
        #expect(store.awaitingSafariPage)
        _ = store.replace(with: try JSONEncoder().encode(rows), fromSafari: true)
        #expect(store.rows == Array(rows.suffix(3)) + Array(rows[150..<152]) + Array(rows.prefix(150)))
        store.requestSafariPage(prepend: true)
        _ = store.replace(with: try JSONEncoder().encode(rows), fromSafari: true)
        #expect(store.lastAppendCount == 0)
        store.requestSafariPage(prepend: true)
        let reopened = YouTubeRecommendationStore(defaults: defaults)
        #expect(reopened.awaitingSafariPage)
        let extra = YouTubeRecommendation(id: "99999999999", title: "New")
        _ = reopened.replace(with: try JSONEncoder().encode(rows + [extra]), fromSafari: true)
        #expect(reopened.rows == [extra] + store.rows)
        _ = reopened.replace(with: try JSONEncoder().encode(rows), fromSafari: true)
        #expect(reopened.rows == [extra] + store.rows)
    }

    @Test func refreshAfterReturningFromPlaybackKeepsTheFullPage() async throws {
        let domain = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = YouTubeRecommendationStore(defaults: defaults)
        let feed = store.continuationFeed()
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
            show(0,2); window.addEventListener('scroll', () => show(2,150), {once:true});
            </script>
            """, baseURL: URL(string: "https://www.youtube.com/"))
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while feed.web.url == nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        _ = await store.loadPage(prepend: false, watched: { _ in [] })
        let saved = store.rows
        try #require(saved.count == 150)
        _ = try await feed.web.evaluateJavaScript("show(149,152); true")
        _ = await store.loadPage(prepend: false, watched: { _ in [] })
        #expect(Array(store.rows.prefix(150)) == saved)
        #expect(store.rows.count == 152)
        #expect(YouTubeRecommendationStore(defaults: defaults).rows == store.rows)
    }

    @Test func repeatedScrollingCollectsTwoFullPagesOf150AndAnAccuratePartialPage() async throws {
        let feed = YouTubeHomeFeed()
        feed.web.loadHTMLString("""
            <meta name="viewport" content="width=device-width">
            <main style="position:absolute;top:0"></main><div style="height:20000px"></div><script>
            window.ytcfg = { get: () => true };
            const id = i => String(i).padStart(11, '0');
            const oldGrid = Array.from({length:28}, (_, i) => ({videoRenderer:{
                videoId:id(i), title:{simpleText:'Video '+i}
            }}));
            window.ytInitialData = {contents:{twoColumnBrowseResultsRenderer:{tabs:[
                {tabRenderer:{selected:true,content:{richGridRenderer:{contents:oldGrid}}}}
            ]}}};
            function mount(start, end) {
                const main = document.querySelector('main');
                main.replaceChildren();
                for (let i = start; i < Math.min(end, 304); i++) {
                    const a = document.createElement('a');
                    a.href = '/watch?v=' + id(i);
                    a.textContent = 'Video '+i;
                    main.appendChild(a);
                }
            }
            let screen = 0;
            window.addEventListener('scroll', () => {
                const step = Math.max(600, window.innerHeight);
                const current = Math.round(window.scrollY / step);
                if (current <= screen) return;
                screen = current;
                const start = 28 + (screen-1)*20;
                if (start >= 304) return;
                // A virtual grid can recycle the first rows of a continuation before
                // the next native poll, e.g. as thumbnail heights settle on iPad.
                mount(start-1, start+10);
                setTimeout(() => mount(start+9, start+20), 40);
            });
            </script>
            """, baseURL: URL(string: "https://www.youtube.com/"))

        let initialData = await feed.collect(interactive: false)
        var rows = YouTubeRecommendation.decode(try #require(initialData))
        try #require(rows.count == 150)
        for size in [150, 4] {
            let next = await feed.nextPage(excluding: Set(rows.map(\.id)))
            guard case let .added(page) = next else { Issue.record("Expected another page"); return }
            #expect(page.count == size)
            rows += page
        }
        #expect(rows.map(\.id) == (0..<304).map { String(format: "%011d", $0) })
        _ = try await feed.web.evaluateJavaScript("window.ytcfg.get = () => false; true")
        let signedOut = await feed.nextPage(excluding: Set(rows.map(\.id)))
        guard case .unavailable = signedOut else { Issue.record("Expected signed-out result"); return }
    }

    @Test func playingBeforeThePageFinishesPreservesTheOtherMountedCardsAndResumes() async throws {
        let suite = "StreamingHome." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = YouTubeRecommendationStore(defaults: defaults)
        let feed = store.continuationFeed()
        let url = try #require(URL(string: "https://m.youtube.com/"))
        feed.web.loadHTMLString("""
            <meta name="viewport" content="width=device-width">
            <style>body{margin:0;overflow:hidden}main{height:300px;overflow-y:auto}a{display:block}</style>
            <main><div style="height:3500px"><section></section></div></main><script>
            window.ytcfg={get:()=>true};
            function add(i) {
                const a=document.createElement('a');
                a.href='/watch?v='+String(i).padStart(11,'0');
                a.textContent='Video '+i;
                document.querySelector('section').appendChild(a);
            }
            for(let i=0;i<4;i++) add(i);
            document.querySelector('main').addEventListener('scroll', () => {
                if(window.resume && !window.done) {
                    window.done=true;
                    for(let i=4;i<154;i++) add(i);
                }
            });
            </script>
            """, baseURL: url)
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while feed.web.url == nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        let loading = Task { await store.loadPage(prepend: false, watched: { _ in [] }) }
        defer { loading.cancel() }
        while store.rows.count < 4 && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        let first = store.rows
        try #require(first.count == 4)
        for row in first { store.memory.glimpse(row.id) }
        loading.cancel()
        _ = await loading.value
        store.memory.setHidden(first[1].id, true)
        let reopened = YouTubeRecommendationStore(defaults: defaults)
        let excluded = reopened.memory.excludedFromCurrentPage(watched: [first[0].id])
        #expect(reopened.rows.filter { !excluded.contains($0.id) } == Array(first.suffix(2)))

        _ = try await feed.web.evaluateJavaScript("window.resume = true")
        let next = await store.loadPage(prepend: false, watched: { _ in [] })
        guard case let .added(additions) = next else { Issue.record("Expected a resumed page"); return }
        #expect(additions.count == 150)
        #expect(store.rows == first + additions)
    }

    @Test func sharingAShortSafariSnapshotKeepsTheEarlierFeed() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = YouTubeRecommendationStore(defaults: defaults)
        let rows = (0..<155).map { YouTubeRecommendation(id: String(format: "%011d", $0), title: "Video") }
        _ = store.replace(with: try JSONEncoder().encode(Array(rows.prefix(152))), fromSafari: true)
        _ = store.replace(with: try JSONEncoder().encode(Array(rows.suffix(3))), fromSafari: true)
        #expect(store.rows == Array(rows.suffix(3)) + rows.prefix(150))
        store.requestSafariPage()
        #expect(store.rows == Array(rows.suffix(3)) + rows.prefix(152))
    }

    @Test func slowMobileContinuationBelowOldMarkerStillLoads() async throws {
        let feed = YouTubeHomeFeed()
        feed.web.loadHTMLString("""
            <meta name="viewport" content="width=device-width">
            <a href="/watch?v=00000000000">Already imported</a>
            <ytm-continuation-item-renderer style="display:block;height:4px"></ytm-continuation-item-renderer>
            <div style="height:6000px"></div>
            <ytm-continuation-item-renderer style="display:block;height:4px"></ytm-continuation-item-renderer>
            <script>
            window.ytcfg = {get: () => true};
            window.addEventListener('scroll', () => {
                if (!window.started && window.scrollY > 2000) {
                    window.started = true;
                    setTimeout(() => {
                        for(let i=1;i<=150;i++) {
                            const a = document.createElement('a');
                            a.href = '/watch?v='+String(i).padStart(11,'0');
                            a.textContent = 'Video '+i;
                            document.body.appendChild(a);
                        }
                    }, 13500);
                }
            });
            </script>
            """, baseURL: URL(string: "https://m.youtube.com/"))
        let result = await feed.collect(interactive: false, excluding: ["00000000000"])
        let rows = YouTubeRecommendation.decode(try #require(result))
        #expect(rows.count == 150)
        #expect(rows.first?.id == "00000000001")
    }

    @Test func safariContinuationPreservesEarlierRowsAndCachesUnseenCards() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let all = (0..<470).map { YouTubeRecommendation(id: String(format: "%011d", $0), title: "Video \($0)") }
        let store = YouTubeRecommendationStore(defaults: defaults)
        #expect(store.replace(with: try JSONEncoder().encode(Array(all.prefix(300))), fromSafari: true))
        #expect(store.rows == Array(all.prefix(150)))
        let restored = YouTubeRecommendationStore(defaults: defaults)
        restored.requestSafariPage()
        #expect(restored.rows == Array(all.prefix(300)))
        restored.requestSafariPage()
        #expect(restored.awaitingSafariPage)
        let overlapping = Array(all.dropFirst(280))
        #expect(restored.replace(with: try JSONEncoder().encode(overlapping), fromSafari: true))
        #expect(restored.lastAppendCount == 150)
        #expect(restored.rows == Array(all.prefix(450)))
        #expect(!restored.awaitingSafariPage)
        restored.requestSafariPage()
        #expect(restored.rows == all)
        restored.requestSafariPage()
        #expect(restored.replace(with: try JSONEncoder().encode(overlapping), fromSafari: true))
        #expect(restored.lastAppendCount == 0)
        #expect(YouTubeRecommendationStore(defaults: defaults).rows == all)
    }

    @Test func savedRecommendationsSupplyArtworkForWatchLaterAndOlderLists() throws {
        let data = try DataManager(inMemory: true)
        let playlist = data.watchLaterPlaylist()
        #expect(playlist.thumbnailURL == nil)
        let row = YouTubeRecommendation(id: "dQw4w9WgXcQ", title: "Saved recommendation")
        data.addToPlaylist(row.video, playlist: playlist)
        let item = try #require(playlist.sortedItems.first)
        // Older Safari and Home imports saved only the video ID and title.
        item.thumbnailURLString = nil
        let expected = try #require(URL(string: "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg"))
        #expect(playlist.thumbnailURL == expected)
        #expect(item.toVideo().thumbnailURLsByQuality.contains(expected))

        item.globalProvider = "dailymotion"
        #expect(item.thumbnailURL == nil)
        data.addToPlaylist(YouTubeRecommendation(id: "aqz-KE-bpKQ", title: "Next video").video, playlist: playlist)
        #expect(playlist.thumbnailURL?.lastPathComponent == "hqdefault.jpg")
        #expect(playlist.thumbnailURL?.deletingLastPathComponent().lastPathComponent == "aqz-KE-bpKQ")

        item.thumbnailURLString = "https://example.org/thumbnail.jpg"
        #expect(playlist.thumbnailURL?.absoluteString == item.thumbnailURLString)
        item.thumbnailURLString = nil
        item.globalProvider = nil
        item.videoID = "invalid/id?"
        #expect(item.thumbnailURL == nil)
    }

    @Test func temporaryPlaybackUsesArrangedOrderWithoutSavingAPlaylist() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsManager(defaults: defaults)
        settings.queueEnabled = true
        let data = try DataManager(inMemory: true)
        let app = AppEnvironment(settingsManager: settings, instancesManager: InstancesManager(defaults: defaults),
                                 dataManager: data, navigationCoordinator: NavigationCoordinator(defaults: defaults))
        let videos = [3, 1, 4, 2].map { Video.metadataUnavailable(for: String(format: "%011d", $0), title: "Video \($0)") }
        let state = app.playerService.state
        let previousMode = state.queueMode
        defer { state.queueMode = previousMode }
        let existingPlaylists = data.playlists().map(\.id)
        // An already playing item lets the real player open it without a network request.
        state.setCurrentVideo(videos[0], stream: nil)
        state.setPlaybackState(.playing)
        app.queueManager.addToQueue(videos[0])
        RecommendationQueue(videos: videos).start(in: app)
        #expect(app.navigationCoordinator.isPlayerExpanded)
        #expect(state.currentVideo == videos[0])
        #expect(state.queue.map(\.video) == Array(videos.dropFirst()))
        #expect(state.queueMode == .normal)
        #expect(data.playlists().map(\.id) == existingPlaylists)
    }

}
#endif
