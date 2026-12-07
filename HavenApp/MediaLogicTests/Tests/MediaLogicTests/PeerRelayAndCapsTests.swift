import XCTest
@testable import MediaLogic

/// Relays chosen by other people, the reaction member cap, and where private
/// bookmarks are looked up.
final class PeerRelayAndCapsTests: XCTestCase {
    private let alice = String(repeating: "a", count: 64)
    private let me = String(repeating: "f", count: 64)

    func testInboxCopiesSkipPrivateAndLoopbackRelays() {
        let relays = InboxTargets.relays(for: [alice], inboxes: [alice: [
            "wss://localhost.", "ws://[::ffff:127.0.0.1]:4869", "wss://192.168.1.4", "wss://nas.local", "wss://a.example.com",
        ]], alreadySent: [])
        XCTAssertEqual(relays, ["wss://a.example.com"])
    }

    func testOnlyPrivateRelaysCountsAsUnknown() {
        XCTAssertEqual(InboxTargets.unknown([alice], inboxes: [alice: ["wss://10.0.0.1"]]), [alice])
    }

    func testThreadReadSkipsTheAuthorsPrivateRelaysButKeepsYours() {
        let urls = ThreadReadRelays.urls(local: "ws://127.0.0.1:7777", read: ["wss://r.example.com"],
                                         authorInbox: ["wss://192.168.0.2", "ws://localhost.:4869", "wss://a.example.com"])
        XCTAssertEqual(urls, ["ws://127.0.0.1:7777", "wss://r.example.com", "wss://a.example.com"])
    }

    func testReactionsUseTheRoomMemberCap() {
        let members = (1...26).map { String(format: "%064x", $0) }
        XCTAssertNil(DMRoom.sendMembers(DMRoom.id(members), me: me))
        let ok = Array(members.prefix(DMRoom.maxMembers))
        XCTAssertEqual(DMRoom.sendMembers(DMRoom.id(ok), me: me), ok.sorted())
        XCTAssertEqual(DMRoom.sendMembers(alice, me: me), [alice])
        XCTAssertNil(DMRoom.sendMembers(me, me: me))
    }

    func testPrivateBookmarksAreSplitOutAndAskedOnlyOfOwnRelays() {
        let open = BookmarkList.Entry.event(String(repeating: "1", count: 64))
        let hidden = BookmarkList.Entry.event(String(repeating: "2", count: 64))
        let parts = BookmarkList.split([open, hidden], privately: [hidden])
        XCTAssertEqual(parts.shared, [open])
        XCTAssertEqual(parts.hidden, [hidden])
        XCTAssertEqual(BookmarkList.privateLookupRelays(own: ["ws://127.0.0.1:7777", "wss://mine.example.com", "WSS://mine.example.com"],
                                                        local: "ws://127.0.0.1:7777"),
                       ["wss://mine.example.com"])
    }
}
