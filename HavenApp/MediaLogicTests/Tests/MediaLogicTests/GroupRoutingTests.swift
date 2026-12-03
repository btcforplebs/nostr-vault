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

    func testRelayKeyPrefersNIP29SelfOverPubkey() {
        // Pyramid relays sign 39000-39002 with `self`; `pubkey` is the operator.
        let both = try! JSONSerialization.data(withJSONObject: ["self": relayKey, "pubkey": stranger])
        XCTAssertEqual(GroupRouting.relayKey(fromInfo: both), .known(relayKey))
        XCTAssertEqual(GroupRouting.verdict(for: event(kind: GroupKinds.metadata, pubkey: relayKey),
                                            relayKey: GroupRouting.relayKey(fromInfo: both)), .accept)
        // A malformed `self` falls back to `pubkey`.
        let badSelf = try! JSONSerialization.data(withJSONObject: ["self": "npub1xyz", "pubkey": relayKey])
        XCTAssertEqual(GroupRouting.relayKey(fromInfo: badSelf), .known(relayKey))
        XCTAssertEqual(GroupRouting.relayKey(fromInfo: Data(#"{"self":"\#(relayKey.uppercased())"}"#.utf8)), .known(relayKey))
    }

    // MARK: - 9000 join confirmations

    private let me = String(repeating: "e", count: 64)
    private let admin = String(repeating: "f", count: 64)

    private func putUser(by signer: String, h: String = "closed") -> GroupWireEvent {
        GroupWireEvent(id: String(repeating: "9", count: 64), pubkey: signer, createdAt: 1, kind: GroupKinds.putUser,
                       tags: [["h", h], ["p", me, "member"]], content: "")
    }

    private var admins: [GroupMember] { [GroupMember(pubkey: admin, roles: ["admin"])] }

    func testPutUserFromNonAdminDoesNotMarkJoined() {
        let fake = putUser(by: stranger)
        // A stranger's 9000 naming us: no admin list, or an admin list without them, or with the relay's key known.
        XCTAssertFalse(GroupRouting.confirmsJoin(fake, ref: refA, member: me, admins: nil, relayKey: .unknown))
        XCTAssertFalse(GroupRouting.confirmsJoin(fake, ref: refA, member: me, admins: admins, relayKey: .known(relayKey)))
        XCTAssertFalse(GroupRouting.confirmsJoin(fake, ref: refA, member: me, admins: [], relayKey: .none))
    }

    func testPutUserFromAdminOrRelayConfirms() {
        XCTAssertTrue(GroupRouting.confirmsJoin(putUser(by: admin), ref: refA, member: me, admins: admins, relayKey: .unknown))
        XCTAssertTrue(GroupRouting.confirmsJoin(putUser(by: relayKey), ref: refA, member: me, admins: nil, relayKey: .known(relayKey)))
        // Still only for our group and for us.
        XCTAssertFalse(GroupRouting.confirmsJoin(putUser(by: admin, h: "other"), ref: refA, member: me, admins: admins, relayKey: .unknown))
        XCTAssertFalse(GroupRouting.confirmsJoin(putUser(by: admin), ref: refA, member: stranger, admins: admins, relayKey: .unknown))
    }

    func testRelaysMemberListConfirmsWithoutAdmins() {
        let list = GroupWireEvent(id: String(repeating: "8", count: 64), pubkey: relayKey, createdAt: 1, kind: GroupKinds.members,
                                  tags: [["d", "closed"], ["p", me]], content: "")
        XCTAssertTrue(GroupRouting.confirmsJoin(list, ref: refA, member: me, admins: nil, relayKey: .unknown))
    }
}
