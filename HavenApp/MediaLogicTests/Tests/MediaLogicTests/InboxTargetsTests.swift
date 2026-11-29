import XCTest
@testable import MediaLogic

final class InboxTargetsTests: XCTestCase {
    private func key(_ n: Int) -> String { String(repeating: String(format: "%x", n % 16), count: 64) }
    private let me = String(repeating: "f", count: 64)

    func testEveryTaggedPersonNotOnlyTheFirst() {
        // §5.2: a reply to Carol's note that tags Alice reached only Carol.
        let carol = key(1), alice = key(2)
        let people = InboxTargets.people(kind: 1, tags: [["e", "x"], ["p", carol], ["p", alice]], selfPubkey: me)
        XCTAssertEqual(people, [carol, alice])
        let relays = InboxTargets.relays(for: people,
                                         inboxes: [carol: ["wss://c.example"], alice: ["wss://a.example"]],
                                         alreadySent: [])
        XCTAssertEqual(relays, ["wss://c.example", "wss://a.example"])
    }

    func testSkipsSelfDuplicatesAndBadKeys() {
        let a = key(3)
        let people = InboxTargets.people(kind: 7, tags: [["p", me], ["p", a], ["p", a.uppercased()], ["p", "npub1xyz"], ["p"]],
                                         selfPubkey: me.uppercased())
        XCTAssertEqual(people, [a])
    }

    func testKinds() {
        let tags = [["p", key(4)]]
        for kind in [1, 6, 7, 16, 1111, 1068, 1018] {
            XCTAssertEqual(InboxTargets.people(kind: kind, tags: tags, selfPubkey: me).count, 1, "kind \(kind)")
        }
        for kind in [0, 3, 4, 14, 1059, 10002, 30023] {
            XCTAssertTrue(InboxTargets.people(kind: kind, tags: tags, selfPubkey: me).isEmpty, "kind \(kind)")
        }
    }

    func testCapsTwelvePeople() {
        let tags = (0..<20).map { i in ["p", String(format: "%064x", i + 1)] }
        let people = InboxTargets.people(kind: 1, tags: tags, selfPubkey: me)
        XCTAssertEqual(people.count, InboxTargets.maxPeople)
        XCTAssertEqual(people.first, String(format: "%064x", 1))
    }

    func testThreeRelaysEachDedupedMinusAlreadySent() {
        let a = key(5), b = key(6)
        let inboxes = [
            a: ["wss://one.example/", "wss://two.example", "wss://three.example", "wss://four.example"],
            b: ["wss://TWO.example", "https://not-a-relay.example", "wss://five.example"],
        ]
        let relays = InboxTargets.relays(for: [a, b], inboxes: inboxes, alreadySent: ["wss://one.example"])
        XCTAssertEqual(relays, ["wss://two.example", "wss://three.example", "wss://five.example"])
    }

    func testUnknownLists() {
        let a = key(7), b = key(8), c = key(9)
        XCTAssertEqual(InboxTargets.unknown([a, b, c], inboxes: [a: ["wss://x.example"], b: []]), [b, c])
    }
}
