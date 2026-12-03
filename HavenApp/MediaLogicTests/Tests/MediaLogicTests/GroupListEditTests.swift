import XCTest
@testable import MediaLogic

/// A4: joining or leaving edits the published kind 10009 by one `group` tag
/// and keeps every other tag exactly as another client wrote it.
final class GroupListEditTests: XCTestCase {
    private let ref = try! GroupRef.make(relay: "wss://groups.example.com", groupId: "study").get()

    private var others: [[String]] {
        [["group", "art", "wss://other.example.com", "Art"],
         ["r", "wss://other.example.com"],
         ["group", "mesh", "ws://abc.fips"],
         ["group", "noRelay"],
         ["custom", "kept", "as", "is"]]
    }

    func testAddAppendsOneTagAndKeepsTheRest() {
        let out = GroupList10009.adding(.init(ref: ref, name: "Study Group"), to: others)
        XCTAssertEqual(Array(out.dropLast()), others)
        XCTAssertEqual(out.last, ["group", "study", "wss://groups.example.com", "Study Group"])
    }

    func testAddWithoutNameHasThreeFields() {
        XCTAssertEqual(GroupList10009.adding(.init(ref: ref, name: nil), to: []), [["group", "study", "wss://groups.example.com"]])
    }

    func testAddIsANoOpWhenTheGroupIsThereUnderAnotherSpelling() {
        let tags = others + [["group", "study", "wss://GROUPS.example.com/", "Old name"]]
        XCTAssertEqual(GroupList10009.adding(.init(ref: ref, name: "Study Group"), to: tags), tags)
    }

    func testRemoveDropsEverySpellingAndNothingElse() {
        let tags = [["group", "study", "wss://groups.example.com/"]] + others + [["group", "study", "wss://groups.example.com", "x"]]
        XCTAssertEqual(GroupList10009.removing(ref, from: tags), others)
    }

    func testRemoveKeepsTheSameIdOnAnotherRelay() {
        let tags = [["group", "study", "wss://elsewhere.example.com"]]
        XCTAssertEqual(GroupList10009.removing(ref, from: tags), tags)
    }

    func testRemoveOfAbsentGroupLeavesTagsUnchanged() {
        XCTAssertEqual(GroupList10009.removing(ref, from: others), others)
    }

    func testRemoveMatchesARelayStringTheAppCannotOpen() {
        let mesh = try! GroupRef.make(relay: "wss://groups.example.com", groupId: "mesh").get()
        let raw = GroupRef(relayURL: "ws://abc.fips", groupId: "mesh")
        XCTAssertEqual(GroupList10009.removing(raw, from: others).count, others.count - 1)
        XCTAssertEqual(GroupList10009.removing(mesh, from: others), others)
    }
}

/// Tory e481a243: at launch, before the 10002, only the default relays were
/// asked, primal's empty 2025 10009 was the newest copy they had, and the
/// Groups section showed nothing. The read now asks the account's own write
/// relays plus the read and profile relays, and the newest copy wins.
final class GroupListReadRelaysTests: XCTestCase {
    private let me = String(repeating: "a", count: 64)

    private func list(_ id: String, at: Int, groups: [[String]]) -> GroupWireEvent {
        GroupWireEvent(id: id, pubkey: me, createdAt: at, kind: GroupKinds.simpleGroupsList, tags: groups, content: "")
    }

    /// What each relay holds; asking a relay gets its copies.
    private func read(_ relays: [String], from held: [String: [GroupWireEvent]]) -> [GroupWireEvent] {
        relays.flatMap { held[$0] ?? [] }
    }

    func testStaleEmptyCopyPlusRealOnWriteRelayGivesOneRow() {
        let held = [
            "wss://relay.primal.net": [list("stale", at: 1_735_000_000, groups: [])],
            "wss://my.write.relay": [list("real", at: 1_796_000_000, groups: [["group", "study", "wss://groups.example.com", "Study"]])],
        ]
        let relays = GroupList10009.readRelays(own: ["wss://my.write.relay"], write: ["wss://relay.primal.net"],
                                               read: ["wss://relay.primal.net/"], profile: ["wss://purplepag.es"])
        let newest = GroupList10009.newest(read(relays, from: held), author: me)
        XCTAssertEqual(newest?.id, "real")
        XCTAssertEqual(newest.map { GroupList10009.entries(of: $0).count }, 1)
    }

    func testWithoutOwnRelaysTheReadAndProfileRelaysAreStillAsked() {
        let relays = GroupList10009.readRelays(own: [], write: ["wss://w"], read: ["wss://r"], profile: ["wss://p"])
        XCTAssertEqual(relays, ["wss://w", "wss://r", "wss://p"])
    }

    func testOwnRelaysComeFirstAndEachRelayIsAskedOnce() {
        let relays = GroupList10009.readRelays(own: ["wss://Own/"], write: ["wss://own", " ", "wss://w"],
                                               read: ["wss://w/"], profile: [""])
        XCTAssertEqual(relays, ["wss://Own/", "wss://w"])
    }
}
