import XCTest
@testable import MediaLogic

final class PublicListAskTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "PublicListAskTests"
    private let publicRelays = ["wss://purplepag.es", "wss://relay.damus.io", "wss://relay.primal.net"]

    override func setUp() {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    func testFirstLaunchAsks() {
        XCTAssertTrue(PublicListAsk.isDue("muteList", account: "aa", defaults: defaults))
    }

    func testAnsweredByPublicRelaySkipsTheRestOfTheDay() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        PublicListAsk.noteAnswered("muteList", account: "aa", answeredBy: ["wss://purplepag.es/"],
                                   publicRelays: publicRelays, defaults: defaults, now: t0)
        XCTAssertFalse(PublicListAsk.isDue("muteList", account: "aa", defaults: defaults, now: t0.addingTimeInterval(3600)))
        XCTAssertTrue(PublicListAsk.isDue("muteList", account: "aa", defaults: defaults, now: t0.addingTimeInterval(86_400)))
    }

    func testOnlyOwnRelayAnsweredAsksAgain() {
        PublicListAsk.noteAnswered("muteList", account: "aa", answeredBy: ["ws://127.0.0.1:3355"],
                                   publicRelays: publicRelays, defaults: defaults)
        XCTAssertTrue(PublicListAsk.isDue("muteList", account: "aa", defaults: defaults))
    }

    func testListsAndAccountsAreSeparate() {
        PublicListAsk.noteAnswered("muteList", account: "aa", answeredBy: ["wss://relay.damus.io"],
                                   publicRelays: publicRelays, defaults: defaults)
        XCTAssertTrue(PublicListAsk.isDue("emojiList", account: "aa", defaults: defaults))
        XCTAssertTrue(PublicListAsk.isDue("muteList", account: "bb", defaults: defaults))
    }
}
