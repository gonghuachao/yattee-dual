//
//  PersonalYouTubeHomeTests.swift
//  YatteeTests
//
//  Video handoff from the account Home page to native playback.
//

import Foundation
import Testing
#if os(iOS)
import SafariServices
#endif
@testable import Yattee

@Suite("YouTube Home video links")
struct PersonalYouTubeHomeTests {
    @Test(arguments: [
        "https://www.youtube.com/watch?list=PL123&v=a_B-c9d8e7F&si=discard",
        "https://m.youtube.com/shorts/a_B-c9d8e7F",
        "https://www.youtube.com/attribution_link?u=%2Fwatch%3Fv%3Da_B-c9d8e7F",
        "https://www.youtube.com/redirect?q=https%3A%2F%2Fyoutu.be%2Fa_B-c9d8e7F",
        "https://youtube.com/live/a_B-c9d8e7F",
        "https://youtu.be/a_B-c9d8e7F?t=1m30s"
    ])
    func selectsOnlyTheVideo(_ link: String) throws {
        let url = try #require(URL(string: link))
        #expect(YouTubeHomeVideo(url)?.url.absoluteString == "https://www.youtube.com/watch?v=a_B-c9d8e7F")
    }

    @Test(arguments: [
        "https://www.youtube.com/", "https://accounts.google.com/",
        "https://youtube.com/redirect?q=https://othersite.example/watch?v=a_B-c9d8e7F",
        "https://www.youtube.com/playlist?list=PL123",
        "https://www.youtube.com.evil.example/watch?v=a_B-c9d8e7F",
        "https://someone@youtube.com/watch?v=a_B-c9d8e7F",
        "http://youtube.com/watch?v=a_B-c9d8e7F", "https://youtu.be/tooShort",
        "https://youtu.be/a_B-c9d8e7!", "https://youtube.com/shorts/a_B-c9d8e7F/extra"
    ])
    func rejectsNonVideoLinks(_ link: String) throws {
        let url = try #require(URL(string: link))
        #expect(YouTubeHomeVideo(url) == nil)
    }

    #if os(iOS)
    @MainActor @Test func safariOffersNativePlaybackOnlyOnAVideoPage() throws {
        let mainPage = try #require(URL(string: "https://www.youtube.com/"))
        let videoPage = try #require(URL(string: "https://www.youtube.com/watch?v=a_B-c9d8e7F"))
        var selected: URL?
        var closed = false
        let home = PersonalYouTubeHome(close: { closed = true }, play: { selected = $0 })
        let delegate = home.makeCoordinator()
        let controller = SFSafariViewController(url: mainPage)

        #expect(delegate.safariViewController(controller, activityItemsFor: mainPage, title: nil).isEmpty)
        let actions = delegate.safariViewController(controller, activityItemsFor: videoPage, title: "Video")
        let play = try #require(actions.first)
        #expect(actions.count == 1)
        #expect(play.canPerform(withActivityItems: [videoPage]))
        play.perform()
        #expect(selected == videoPage)
        delegate.safariViewControllerDidFinish(controller)
        #expect(closed)
    }

    @MainActor @Test func handsOffOnlyWhileTheFeedIsOpen() throws {
        let navigation = NavigationCoordinator()
        let link = try #require(URL(string: "https://youtu.be/a_B-c9d8e7F?t=1m30s&si=discard"))
        let canonical = try #require(YouTubeHomeVideo(link)?.url)
        #expect(!navigation.playFromPersonalHome(link))
        navigation.personalHomePresented = true
        #expect(navigation.playFromPersonalHome(link))
        #expect(!navigation.personalHomePresented)
        #expect(navigation.personalHomePlayback == .play(canonical, startTime: 90))
        navigation.dismissPresentations()
        #expect(navigation.personalHomePlayback == nil)
    }
    #endif
}
