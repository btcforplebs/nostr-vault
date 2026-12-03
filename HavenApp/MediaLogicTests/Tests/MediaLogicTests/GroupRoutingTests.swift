import XCTest
@testable import MediaLogic

/// A group relay can only touch its own groups (Tron, Android #2946): sub
/// ids are ours, so relay B sending "EVENT gc-1 …" must not land in relay
/// A's chat, and only the relay's own key may say who is in a group.
final class GroupRoutingTests: XCTestCase {
    private let relayA = "wss://groups-a.example"
    private let relayB = "wss://groups-b.example"
    private let relayKey = String(repeating: "a", count: 64)
    private let stranger = String(repeating: "b", count: 64)

    private var refA: GroupRef { GroupRef(relayURL: relayA, groupId: "closed") }
    private var refB: GroupRef { GroupRef(relayURL: relayB, groupId: "open") }
    private var subs: [String: (ref: GroupRef, role: GroupSubRole)] {
        ["gc-1": (refA, .content), "gj-2": (refA, .joinWatch), "gc-3": (refB, .content)]
    }

    private func event(kind: Int, pubkey: String, d: String = "closed") -> GroupWireEvent {
        GroupWireEvent(id: String(repeating: "c", count: 64), pubkey: pubkey, createdAt: 1, kind: kind,
                       tags: [["d", d], ["p", stranger]], content: "")
    }

    func testFrameFromRelayBCannotLandInRelayAsGroup() {
        // Relay B reuses relay A's content and join-watch sub ids.
        XCTAssertNil(GroupRouting.route("gc-1", from: relayB, in: subs))
        XCTAssertNil(GroupRouting.route("gj-2", from: relayB, in: subs))
        // The relay each sub went to still gets through, to its own group only.
        XCTAssertEqual(GroupRouting.route("gc-1", from: relayA, in: subs)?.ref, refA)
        XCTAssertEqual(GroupRouting.route("gc-3", from: relayB, in: subs)?.ref, refB)
        XCTAssertNil(GroupRouting.route("gc-9", from: relayA, in: subs))
    }

    func testAnswersCountOnlyFromTheirOwnRelay() {
        XCTAssertTrue(GroupRouting.owns(refA, relayA))
        XCTAssertFalse(GroupRouting.owns(refA, relayB))
        // Same host, other relay path or scheme is another relay.
        XCTAssertFalse(GroupRouting.owns(refA, relayA + "/other"))
    }

    func testMembershipNeedsTheRelaysOwnKey() {
        for kind in [GroupKinds.metadata, GroupKinds.admins, GroupKinds.members] {
            XCTAssertEqual(GroupRouting.verdict(for: event(kind: kind, pubkey: relayKey), relayKey: .known(relayKey)), .accept)
            // A 39002 listing us, signed by anyone else, is no "Joined".
            XCTAssertEqual(GroupRouting.verdict(for: event(kind: kind, pubkey: stranger), relayKey: .known(relayKey)), .drop)
            XCTAssertEqual(GroupRouting.verdict(for: event(kind: kind, pubkey: relayKey), relayKey: .unknown), .wait)
            XCTAssertEqual(GroupRouting.verdict(for: event(kind: kind, pubkey: relayKey), relayKey: .none), .drop)
        }
        // Chat and moderation events are signed by people, not the relay.
        XCTAssertEqual(GroupRouting.verdict(for: event(kind: GroupKinds.chat, pubkey: stranger), relayKey: .unknown), .accept)
        XCTAssertEqual(GroupRouting.verdict(for: event(kind: GroupKinds.putUser, pubkey: stranger), relayKey: .none), .accept)
    }

    func testRelayKeyFromNIP11() {
        let doc = try! JSONSerialization.data(withJSONObject: ["name": "g", "pubkey": " \(relayKey.uppercased()) "])
        XCTAssertEqual(GroupRouting.relayKey(fromInfo: doc), .known(relayKey))
        XCTAssertEqual(GroupRouting.relayKey(fromInfo: Data(#"{"pubkey":"npub1xyz"}"#.utf8)), .none)
        XCTAssertEqual(GroupRouting.relayKey(fromInfo: Data(#"{"name":"g"}"#.utf8)), .none)
        XCTAssertEqual(GroupRouting.relayKey(fromInfo: Data("<html>".utf8)), .none)
        XCTAssertEqual(GroupRouting.relayKey(fromInfo: nil), .none)
    }
}
