import XCTest
@testable import MediaLogic

final class DMSendRelaysTests: XCTestCase {
    func testMessageInboxFirstCappedAtThree() {
        let picked = DMSendRelays.pick(dmInbox: ["wss://a.example", "wss://b.example/", "wss://B.example", "wss://c.example", "wss://d.example"],
                                       inbox: ["wss://x.example"], ownWrite: ["wss://mine.example"])
        XCTAssertEqual(picked, ["wss://a.example", "wss://b.example", "wss://c.example"])
    }

    func testRelayListInboxWhenNoMessageInbox() {
        XCTAssertEqual(DMSendRelays.pick(dmInbox: ["ws://127.0.0.1:7777"], inbox: ["wss://x.example", "ws://localhost:1"],
                                         ownWrite: ["wss://mine.example"]),
                       ["wss://x.example"])
    }

    func testOwnWriteLast() {
        XCTAssertEqual(DMSendRelays.pick(dmInbox: nil, inbox: [], ownWrite: ["wss://m1", "wss://m2", "wss://m3", "wss://m4"]),
                       ["wss://m1", "wss://m2", "wss://m3"])
    }

    func testOneSourceNotMixed() {
        XCTAssertEqual(DMSendRelays.pick(dmInbox: ["wss://a.example"], inbox: ["wss://x.example"], ownWrite: []), ["wss://a.example"])
    }

    /// Their lists can't point this device at the local network, CGNAT or the mesh; a list
    /// with no public relay falls through to the next source.
    func testRecipientListsPublicOnly() {
        let hostile = ["ws://192.168.1.5", "wss://nas.local", "wss://node.fips", "wss://100.80.1.1", "wss://localhost.", "wss://[::ffff:127.0.0.1]"]
        XCTAssertEqual(DMSendRelays.pick(dmInbox: hostile + ["wss://inbox.example"], inbox: nil, ownWrite: []), ["wss://inbox.example"])
        XCTAssertEqual(DMSendRelays.pick(dmInbox: hostile, inbox: ["wss://x.example", "ws://10.0.0.2"], ownWrite: []), ["wss://x.example"])
        XCTAssertEqual(DMSendRelays.pick(dmInbox: hostile, inbox: hostile, ownWrite: ["wss://mine.example"]), ["wss://mine.example"])
    }
}
