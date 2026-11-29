//
//  YouTubeChannelSubscriptionTests.swift
//  YatteeTests
//
//  Channel subscriptions are confirmed on the corresponding official YouTube page.
//

import Foundation
import Testing
@testable import Yattee

@Suite struct YouTubeChannelSubscriptionTests {
    @Test func opensTheOfficialCreatorChannelForConfirmation() {
        let id = "UCXUPKJO5MZQN11PqgIvyuvQ"
        #expect(ChannelID.global(id).youTubeSubscriptionURL?.absoluteString == "https://www.youtube.com/channel/" + id + "?sub_confirmation=1")
        let handle = ChannelID.global("@摄影频道").youTubeSubscriptionURL
        #expect(handle?.path(percentEncoded: false) == "/@摄影频道")
        #expect(handle?.host == "www.youtube.com")
        #expect(ChannelID.global(id, provider: "another-provider").youTubeSubscriptionURL == nil)
        #expect(ChannelID.global("@video/other").youTubeSubscriptionURL == nil)
        #expect(ChannelID.global("unknown").youTubeSubscriptionURL == nil)
    }
}
