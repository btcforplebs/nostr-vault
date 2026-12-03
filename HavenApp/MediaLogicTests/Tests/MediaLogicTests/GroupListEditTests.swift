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
