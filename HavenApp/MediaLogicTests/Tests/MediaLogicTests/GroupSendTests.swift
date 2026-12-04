import XCTest
@testable import MediaLogic

/// Every group send and join ends in a state you can see (groups rebuild
/// A1; the October Apple code dropped sends with no socket silently).
final class GroupSendTests: XCTestCase {
    private let id = String(repeating: "6", count: 64)
    private func ok(_ accepted: Bool, _ msg: String = "", id: String? = nil) -> GroupFrames.Answer {
        .ok(eventId: id ?? self.id, accepted: accepted, message: msg)
    }

    func testParsesOkAndClosedFrames() {
        XCTAssertEqual(GroupFrames.answer(["OK", id.uppercased(), true, ""]), ok(true))
        XCTAssertEqual(GroupFrames.answer(["OK", id, false]), ok(false))
        XCTAssertEqual(GroupFrames.answer(["CLOSED", "s", "auth-required: x"]), .closed(subscription: "s", message: "auth-required: x"))
        XCTAssertNil(GroupFrames.answer(["OK", id]))
        XCTAssertNil(GroupFrames.answer(["EVENT", "s", [:]]))
        XCTAssertNil(GroupFrames.answer([]))
    }

    func testReasonDropsMachinePrefix() {
        XCTAssertEqual(GroupFrames.reason("restricted: you are not a member of this group"), "You are not a member of this group")
        XCTAssertEqual(GroupFrames.reason("  "), "The relay turned it down.")
        XCTAssertEqual(GroupFrames.reason("see https://x.com: nope"), "See https://x.com: nope")
        XCTAssertTrue(GroupFrames.isAuthRequired("Auth-Required: please"))
    }

    func testSentOnceOnAcceptOtherEventsIgnored() {
        var s = GroupSend(eventId: id)
        XCTAssertNil(s.record(ok(true, id: String(repeating: "7", count: 64))))
        XCTAssertNil(s.record(.closed(subscription: "x", message: "")))
        XCTAssertEqual(s.record(ok(true)), .sent)
        XCTAssertNil(s.record(ok(false, "blocked: x")))
        XCTAssertNil(s.expire())
        XCTAssertEqual(s.state, .sent)
    }

    func testAuthRequiredWaitsForTheResendOnce() {
        var s = GroupSend(eventId: id)
        XCTAssertNil(s.record(ok(false, "auth-required: sign in")))
        XCTAssertEqual(s.state, .sending)
        XCTAssertEqual(s.record(ok(false, "auth-required: sign in")), .failed("Sign in"))
    }

    func testAuthRequiredWithNobodyResendingIsFinal() {
        var s = GroupSend(eventId: id)
        XCTAssertEqual(s.record(ok(false, "auth-required: sign in"), willResend: false), .failed("Sign in"))
    }

    func testDuplicateIsSent() {
        var s = GroupSend(eventId: id)
        XCTAssertEqual(s.record(ok(false, "duplicate: have it")), .sent)
    }

    func testRefusalNoSocketAndTimeoutFail() {
        var a = GroupSend(eventId: id)
        XCTAssertEqual(a.record(ok(false, "restricted: not a member")), .failed("Not a member"))
        var b = GroupSend(eventId: id)
        XCTAssertEqual(b.disconnected(), .failed(GroupSend.noConnection))
        var c = GroupSend(eventId: id)
        XCTAssertEqual(c.expire(), .failed(GroupSend.timedOut))
    }

    func testJoinNeedsOkAndMembership() {
        var j = GroupJoin(eventId: id)
        XCTAssertEqual(j.record(ok(true)), .requested)
        XCTAssertEqual(j.memberConfirmed(), .joined)
        XCTAssertNil(j.expire())
    }

    func testAlreadyAMemberIsJoined() {
        var j = GroupJoin(eventId: id)
        XCTAssertEqual(j.record(ok(false, "duplicate: already a member")), .joined)
        // relay29 v0.5.1 answers a re-join this way.
        var b = GroupJoin(eventId: id)
        XCTAssertEqual(b.record(ok(false, "blocked: already a member")), .joined)
        var c = GroupJoin(eventId: id)
        XCTAssertEqual(c.record(ok(false, "already a member")), .joined)
        var d = GroupJoin(eventId: id)
        XCTAssertEqual(d.record(ok(false, "blocked: you are banned")), .failed(GroupFrames.reason("blocked: you are banned")))
        XCTAssertNil(j.expire())
    }

    func testMembershipBeforeOkStillJoins() {
        var j = GroupJoin(eventId: id)
        XCTAssertNil(j.memberConfirmed())
        XCTAssertEqual(j.record(ok(true)), .joined)
    }

    func testRejectedJoinShowsReasonAndPendingWaits() {
        var a = GroupJoin(eventId: id)
        XCTAssertEqual(a.record(ok(false, "restricted: invite code required")), .failed("Invite code required"))
        XCTAssertNil(a.memberConfirmed())
        var b = GroupJoin(eventId: id)
        _ = b.record(ok(true))
        XCTAssertEqual(b.expire(), .waiting)
        XCTAssertNil(b.memberConfirmed())
        var c = GroupJoin(eventId: id)
        XCTAssertEqual(c.expire(), .failed(GroupSend.timedOut))
        var d = GroupJoin(eventId: id)
        XCTAssertEqual(d.disconnected(), .failed(GroupSend.noConnection))
    }
}
