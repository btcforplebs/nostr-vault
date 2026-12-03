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
