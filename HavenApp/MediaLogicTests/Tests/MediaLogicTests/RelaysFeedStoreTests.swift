import XCTest
@testable import MediaLogic

/// The Relays feed's relay set (plan §2b-2c): clean addresses, a cap of 10,
/// one set per account, nothing public dropped silently.
final class RelaysFeedStoreTests: XCTestCase {
    private let alice = String(repeating: "a", count: 64)
    private let bob = String(repeating: "b", count: 64)

    func testPastedAddressesAreCleaned() {
        XCTAssertEqual(RelaysFeedSelection.normalise("relay.primal.net"), "wss://relay.primal.net")
        XCTAssertEqual(RelaysFeedSelection.normalise("  WSS://Relay.Primal.NET/  "), "wss://relay.primal.net")
        XCTAssertEqual(RelaysFeedSelection.normalise("wss://relay.example.com/inbox/#frag"), "wss://relay.example.com/inbox")
        XCTAssertEqual(RelaysFeedSelection.normalise("wss://relay.example.com:4848"), "wss://relay.example.com:4848")
    }

    func testOnlyRelayAddressesPass() {
        for bad in ["", "not a relay", "https://relay.example.com", "ws://relay.example.com",
                    "wss://", "wss://user:pw@relay.example.com", "wss://192.168.1.4", "wss://10.0.0.2"] {
            XCTAssertNil(RelaysFeedSelection.normalise(bad), bad)
        }
    }

    /// This device and `.local` names: the user typed them, so their own
    /// network's relay may be read, plain `ws://` included.
    func testOwnDeviceAndLocalNamesAreAllowed() {
        XCTAssertEqual(RelaysFeedSelection.normalise("ws://127.0.0.1:7777"), "ws://127.0.0.1:7777")
        XCTAssertEqual(RelaysFeedSelection.normalise("ws://localhost:4869"), "ws://localhost:4869")
        XCTAssertEqual(RelaysFeedSelection.normalise("ws://umbrel.local:4848"), "ws://umbrel.local:4848")
    }

    func testCapsAtTen() {
        var s = RelaysFeedSelection()
        for i in 0..<12 { s.toggle("wss://r\(i).example.com") }
        XCTAssertEqual(s.selected.count, RelaysFeedSelection.maxSelected)
        XCTAssertFalse(s.toggle("wss://r11.example.com"), "an 11th pick is refused")
        XCTAssertTrue(s.toggle("wss://r0.example.com"), "unpicking always works")
        XCTAssertEqual(s.selected.count, 9)
        // Pasting while full keeps the relay but doesn't pick it.
        for i in 20..<21 { s.toggle("wss://r\(i).example.com") }
        XCTAssertEqual(s.addPasted("relay.extra.com"), "wss://relay.extra.com")
        XCTAssertFalse(s.selected.contains("wss://relay.extra.com"))
        XCTAssertTrue(s.extra.contains("wss://relay.extra.com"))
    }

    func testEachAccountKeepsItsOwnSet() {
        var all = RelaysFeedSelections()
        var a = RelaysFeedSelection(); a.toggle("wss://a.example.com")
        var b = RelaysFeedSelection(); _ = b.addPasted("b.example.com")
        all.set(a, for: alice)
        all.set(b, for: bob.uppercased())
        let back = RelaysFeedSelections.decode(all.encoded())
        XCTAssertEqual(back.selection(for: alice).selected, ["wss://a.example.com"])
        XCTAssertEqual(back.selection(for: bob).selected, ["wss://b.example.com"])
        XCTAssertEqual(back.selection(for: bob).extra, ["wss://b.example.com"])
        XCTAssertTrue(back.selection(for: String(repeating: "c", count: 64)).isEmpty)
    }

    func testDamagedSaveIsEmptyAndBadEntriesDrop() {
        XCTAssertEqual(RelaysFeedSelections.decode(Data("nope".utf8)), RelaysFeedSelections())
        let json = #"{"\#(alice)":{"selected":["wss://ok.example.com","wss://10.0.0.1","junk"],"extra":[]}}"#
        XCTAssertEqual(RelaysFeedSelections.decode(Data(json.utf8)).selection(for: alice).selected, ["wss://ok.example.com"])
    }

    /// A picked relay later taken off the account's list stays picked and
    /// moves to Other relays.
    func testPickedRelayOffTheListMovesToOther() {
        var s = RelaysFeedSelection()
        s.toggle("wss://gone.example.com")
        s.toggle("wss://kept.example.com")
        XCTAssertEqual(s.otherRelays(ownList: ["wss://kept.example.com"]), ["wss://gone.example.com"])
        XCTAssertEqual(s.selected.count, 2)
    }

    func testYourRelaysArePublicOnesInListOrder() {
        let own = RelaysFeedSelection.ownRelays(
            read: ["wss://relay.primal.net", "ws://127.0.0.1:4869", "wss://both.example.com/"],
            write: ["wss://both.example.com", "wss://write.example.com", "wss://192.168.0.9"])
        XCTAssertEqual(own.map(\.url), ["wss://relay.primal.net", "wss://both.example.com", "wss://write.example.com"])
        XCTAssertEqual(own.map(\.read), [true, true, false])
        XCTAssertEqual(own.map(\.write), [false, true, true])
    }

    func testChipTitle() {
        XCTAssertEqual(RelaysFeedSelection.chipTitle([]), "Pick relays")
        XCTAssertEqual(RelaysFeedSelection.chipTitle(["wss://relay.primal.net"]), "relay.primal.net")
        XCTAssertEqual(RelaysFeedSelection.chipTitle(["wss://a.com", "wss://b.com", "wss://c.com"]), "3 relays")
        XCTAssertEqual(RelaysFeedSelection.host("ws://127.0.0.1:10647"), "127.0.0.1:10647")
        XCTAssertEqual(RelaysFeedSelection.host("wss://relay.example.com/inbox"), "relay.example.com/inbox")
    }
}
