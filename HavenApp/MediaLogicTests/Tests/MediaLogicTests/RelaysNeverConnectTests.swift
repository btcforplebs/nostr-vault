import XCTest
@testable import MediaLogic

/// Relays low note, Apple half (Android #3109 + #3110).
final class RelaysNeverConnectTests: XCTestCase {
    private let own = "wss://only.example"
    private func blocks(_ hosts: String...) -> (String) -> Bool {
        { url in hosts.contains { url.contains($0) } }
    }

    /// A one-relay account with purplepag.es on Never Connect: stop, name it.
    func testNeverConnectIndexerStopsTheFollowWithItsName() {
        let reason = FollowPublishFailure.neverConnect(own: [own], answeredBy: [own], blocked: blocks("purplepag.es"))
        XCTAssertEqual(reason, .onNeverConnect(["purplepag.es"]))
        XCTAssertEqual(reason?.message(follow: true),
                       "Couldn't follow: purplepag.es is on your Never Connect list, and your newest follow list can't be checked without it. Nothing changed. Take it off Never Connect, or add another relay, in Settings › Relays, then try again.")
    }

    /// A plain timeout (nothing blocked, a relay not answering) is not a
    /// Never Connect stop: the 12-03 retry keeps going.
    func testTimeoutStillRetries() {
        XCTAssertNil(FollowPublishFailure.neverConnect(own: [own], answeredBy: [], blocked: { _ in false }))
        let mine = ["wss://a.example", "wss://b.example", "wss://c.example"]
        // One own relay blocked, another just didn't answer: transient, retry.
        XCTAssertNil(FollowPublishFailure.neverConnect(own: mine, answeredBy: ["wss://a.example"], blocked: blocks("c.example")))
        guard case .wait = FollowSendRetry.step(ListMerge.EditBase<Int>.unknown, required: false) else {
            return XCTFail("an unknown list must wait and retry")
        }
    }

    func testOwnRelayOnNeverConnectIsNamedWhenTheRestAnswered() {
        let mine = ["wss://a.example", "wss://b.example", "wss://c.example"]
        XCTAssertEqual(FollowPublishFailure.neverConnect(own: mine, answeredBy: ["wss://a.example", "wss://b.example/"],
                                                         blocked: blocks("c.example")),
                       .onNeverConnect(["c.example"]))
    }

    func testRelaysPageNoteNamesTheBlockedIndexer() {
        XCTAssertEqual(RelayListsUnknownNote.blockedIndexers(blocked: blocks("user.kindpag.es")), ["user.kindpag.es"])
        XCTAssertEqual(RelayListsUnknownNote.text(relayListKnown: false, dmListKnown: true, blockedIndexers: ["purplepag.es"]),
                       "purplepag.es is on your Never Connect list, and your current relay list can't be checked without it. Edits to it are kept on this device and not published. To publish, take it off Never Connect.")
        // Nothing blocked: the old text, unchanged.
        XCTAssertEqual(RelayListsUnknownNote.text(relayListKnown: false, dmListKnown: false, blockedIndexers: []),
                       "Your relay list and DM inbox didn't load. Edits to them are kept on this device and not published.")
        XCTAssertNil(RelayListsUnknownNote.text(relayListKnown: true, dmListKnown: true, blockedIndexers: ["purplepag.es"]))
    }
}
