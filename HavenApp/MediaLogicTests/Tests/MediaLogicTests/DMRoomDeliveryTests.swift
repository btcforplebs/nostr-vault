import XCTest
@testable import MediaLogic

/// Plan §4: a group-chat message is sent only once it reached every member.
final class DMRoomDeliveryTests: XCTestCase {
    func testDeliveredOnlyWhenEveryMemberGotIt() {
        var d = DMRoomDelivery(relayCounts: [("alice", 2), ("bob", 1)])
        XCTAssertNil(d.record("alice", accepted: true))
        XCTAssertNil(d.record("alice", accepted: true))
        XCTAssertEqual(d.record("bob", accepted: true), .delivered)
        XCTAssertNil(d.record("bob", accepted: true))
    }

    func testOneMemberRefusedNamesThem() {
        var d = DMRoomDelivery(relayCounts: [("alice", 1), ("bob", 2)])
        XCTAssertNil(d.record("bob", accepted: false))
        XCTAssertNil(d.record("alice", accepted: true))
        XCTAssertEqual(d.record("bob", accepted: false), .failed(missed: ["bob"], why: DMDelivery.noneTookIt(2)))
    }

    func testMemberWithNoRelaysIsMissedAtOnce() {
        var d = DMRoomDelivery(relayCounts: [("alice", 1), ("bob", 0)])
        XCTAssertNil(d.outcome)
        XCTAssertEqual(d.record("alice", accepted: true), .failed(missed: ["bob"], why: DMDelivery.noRelays()))
        let none = DMRoomDelivery(relayCounts: [("alice", 0), ("bob", 0)])
        XCTAssertEqual(none.outcome, .failed(missed: ["alice", "bob"], why: DMDelivery.noRelays()))
    }

    /// B6 (Tron LOW): a member with no inbox list gets the wrap on the
    /// sender's own write relays, which they never read. That relay taking
    /// it must not count them as reached.
    func testOnlyTheSendersOwnWriteRelayTakingItIsNotDelivered() {
        let own = ["wss://my-write.example"]
        // Where it is published: the fallback still picks the sender's relay.
        XCTAssertEqual(DMSendRelays.pick(dmInbox: nil, inbox: nil, ownWrite: own), own)
        // What counts for the member: none of theirs.
        XCTAssertEqual(DMRoomDelivery.theirRelayCount(dmInbox: nil, inbox: nil), 0)
        var d = DMRoomDelivery(relayCounts: [("alice", 1),
                                             ("bob", DMRoomDelivery.theirRelayCount(dmInbox: nil, inbox: nil))])
        // Bob's only "relay" (the sender's own) takes it: ignored.
        XCTAssertNil(d.record("bob", accepted: true))
        XCTAssertEqual(d.record("alice", accepted: true), .failed(missed: ["bob"], why: DMDelivery.noRelays()))
    }

    func testTheirOwnListsStillCount() {
        XCTAssertEqual(DMRoomDelivery.theirRelayCount(dmInbox: ["wss://a.example", "wss://b.example"], inbox: nil), 2)
        XCTAssertEqual(DMRoomDelivery.theirRelayCount(dmInbox: [], inbox: ["wss://c.example"]), 1)
        XCTAssertEqual(DMRoomDelivery.theirRelayCount(dmInbox: ["ws://127.0.0.1:3355"], inbox: nil), 0)
    }

    /// The room counts each member's own relays, not the publish list.
    func testRoomSendingTalliesTheirRelaysNotTheFallback() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let src = try String(contentsOf: app.appendingPathComponent("HavenApp/Services/DM/DMService+RoomSending.swift"), encoding: .utf8)
        XCTAssertFalse(src.contains("relayCounts: lookups.map { ($0.member, $0.relays.count) }"))
        XCTAssertTrue(src.contains("relayCounts: lookups.map { ($0.member, $0.theirs) }"))
        XCTAssertTrue(src.contains("DMRoomDelivery.theirRelayCount(dmInbox: nostr.dmRelayLists[$0], inbox: nostr.relayLists[$0])"))
    }

    func testDeadlineMissesOnlyThoseStillWaiting() {
        var d = DMRoomDelivery(relayCounts: [("alice", 1), ("bob", 1), ("carol", 3)])
        XCTAssertNil(d.record("bob", accepted: true))
        XCTAssertEqual(d.expire(), .failed(missed: ["alice", "carol"], why: DMDelivery.timedOut))
        XCTAssertNil(d.expire())
        XCTAssertNil(d.record("alice", accepted: true))
    }

    func testUnknownMemberIgnored() {
        var d = DMRoomDelivery(relayCounts: [("alice", 1)])
        XCTAssertNil(d.record("mallory", accepted: true))
        XCTAssertEqual(d.record("alice", accepted: true), .delivered)
    }

    func testText() {
        XCTAssertEqual(DMRoomDelivery.text(missed: ["Bob"], why: DMDelivery.timedOut),
                       "Not delivered to Bob: their relays didn't answer.")
        XCTAssertEqual(DMRoomDelivery.text(missed: ["Bob", "Carol"], why: DMDelivery.noRelays()),
                       "Not delivered to Bob and 1 other: no relays found for them.")
        XCTAssertEqual(DMRoomDelivery.text(missed: ["Bob", "Carol", "Dan"], why: DMDelivery.noneTookIt(2)),
                       "Not delivered to Bob and 2 others: none of their 2 relays took it.")
    }

    /// #2948 MUST 2: after a relaunch a room message offers Remove only.
    func testRetryInARoomOnlyWhileTheMissedListIsKnown() {
        XCTAssertTrue(DMRoomDelivery.mayRetry(inRoom: true, hasResend: true))
        XCTAssertFalse(DMRoomDelivery.mayRetry(inRoom: true, hasResend: false))
        XCTAssertTrue(DMRoomDelivery.mayRetry(inRoom: false, hasResend: false))
    }
}
