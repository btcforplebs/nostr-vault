import XCTest
@testable import MediaLogic

/// Whose face the folded voice circle shows (plan §6): sticky, a minimum
/// dwell, a short hand-over, a hold before the group picture, never you, and
/// nobody from outside your web.
final class GroupVoiceSpeakerPickTests: XCTestCase {
    private let me = String(repeating: "c", count: 64)
    private let alice = String(repeating: "a", count: 64)
    private let bob = String(repeating: "b", count: 64)
    private let stranger = String(repeating: "e", count: 64)
    private let t0 = Date(timeIntervalSince1970: 1_000_000)
    private var room: Set<String> { [alice, bob, stranger] }

    private func step(_ p: GroupVoiceSpeakerPick, _ speaking: [String], at s: TimeInterval,
                      room: Set<String>? = nil) -> GroupVoiceSpeakerPick {
        p.next(speaking: speaking, inRoom: room ?? self.room, me: me,
               showsFace: { $0 != self.stranger }, now: t0.addingTimeInterval(s))
    }

    func testNumbersMatchTheWebHelper() {
        XCTAssertEqual(GroupVoiceSpeakerPick.dwell, 1.5)
        XCTAssertEqual(GroupVoiceSpeakerPick.handOver, 0.6)
        XCTAssertEqual(GroupVoiceSpeakerPick.hold, 2.0)
        XCTAssertEqual(GroupVoiceSpeakerPick.fade, 0.2)
    }

    func testNobodyTalkingShowsTheGroupPicture() {
        let p = step(GroupVoiceSpeakerPick(), [], at: 0)
        XCTAssertNil(p.shown)
        XCTAssertNil(p.deadline)
    }

    func testLoudestSpeakerComesUp() {
        let p = step(GroupVoiceSpeakerPick(), [bob, alice], at: 0)
        XCTAssertEqual(p.shown, bob)
    }

    func testStickyWhileStillTalkingEvenIfSomeoneLouderStarts() {
        var p = step(GroupVoiceSpeakerPick(), [alice], at: 0)
        p = step(p, [bob, alice], at: 5)
        XCTAssertEqual(p.shown, alice)
    }

    func testANewFaceStaysForTheDwellEvenIfTheyGoQuiet() {
        var p = step(GroupVoiceSpeakerPick(), [alice], at: 0)
        p = step(p, [bob], at: 0.3)
        XCTAssertEqual(p.shown, alice, "inside the 1.5 s dwell")
        XCTAssertEqual(p.deadline?.timeIntervalSince(t0) ?? -1, 1.5, accuracy: 0.001, "wake at the dwell's end (0.3 + 0.6 < 1.5)")
        p = step(p, [bob], at: 1.5)
        XCTAssertEqual(p.shown, bob)
    }

    func testHandOverWaitsForShortQuiet() {
        var p = step(GroupVoiceSpeakerPick(), [alice], at: 0)
        p = step(p, [bob], at: 3)
        XCTAssertEqual(p.shown, alice, "a breath between words is not a hand-over")
        XCTAssertEqual(p.deadline?.timeIntervalSince(t0) ?? -1, 3.6, accuracy: 0.001)
        p = step(p, [bob], at: 3.5)
        XCTAssertEqual(p.shown, alice)
        p = step(p, [bob], at: 3.61)
        XCTAssertEqual(p.shown, bob)
    }

    func testTalkingAgainCancelsTheHandOver() {
        var p = step(GroupVoiceSpeakerPick(), [alice], at: 0)
        p = step(p, [bob], at: 3)
        p = step(p, [alice, bob], at: 3.4)
        p = step(p, [bob], at: 3.8)
        XCTAssertEqual(p.shown, alice, "the quiet restarted at 3.8")
        p = step(p, [bob], at: 4.41)
        XCTAssertEqual(p.shown, bob)
    }

    func testHoldsTheLastFaceBeforeTheGroupPicture() {
        var p = step(GroupVoiceSpeakerPick(), [alice], at: 0)
        p = step(p, [], at: 3)
        XCTAssertEqual(p.shown, alice)
        XCTAssertEqual(p.deadline?.timeIntervalSince(t0) ?? -1, 5, accuracy: 0.001)
        p = step(p, [], at: 4.9)
        XCTAssertEqual(p.shown, alice)
        p = step(p, [], at: 5.01)
        XCTAssertNil(p.shown)
        XCTAssertNil(p.deadline)
    }

    func testOnlyYouTalkingIsTheGroupPicture() {
        let p = step(GroupVoiceSpeakerPick(), [me.uppercased()], at: 0)
        XCTAssertNil(p.shown)
        // Even if a caller lists you in the room.
        let q = step(GroupVoiceSpeakerPick(), [me, alice], at: 0, room: [me, alice])
        XCTAssertEqual(q.shown, alice)
    }

    func testDwellHoldsAFacePastTheHandOver() {
        var p = step(GroupVoiceSpeakerPick(), [alice], at: 0)
        p = step(p, [bob], at: 0.1)
        p = step(p, [bob], at: 0.8)
        XCTAssertEqual(p.shown, alice, "0.7 s quiet is past the hand-over, but only 0.8 s on screen")
        p = step(p, [bob], at: 1.5)
        XCTAssertEqual(p.shown, bob)
    }

    func testSomeoneWhoLeftIsDroppedAtOnce() {
        var p = step(GroupVoiceSpeakerPick(), [alice], at: 0)
        p = step(p, [alice], at: 0.2, room: [bob])
        XCTAssertNil(p.shown, "no dwell or hold for someone gone")
    }

    func testOutsideYourWebNeverShowsAFace() {
        var p = step(GroupVoiceSpeakerPick(), [stranger], at: 0)
        XCTAssertNil(p.shown)
        p = step(p, [stranger, alice], at: 1)
        XCTAssertEqual(p.shown, alice, "a stranger being louder doesn't hide a friend")
    }

    func testShowsFaceUsesTheWebGate() {
        let web = WebGate.Web(own: [me], web: [alice], loose: [bob], blocked: [stranger])
        XCTAssertTrue(GroupVoiceSpeakerPick.showsFace(me, in: web, me: me))
        XCTAssertTrue(GroupVoiceSpeakerPick.showsFace(alice.uppercased(), in: web, me: me))
        XCTAssertFalse(GroupVoiceSpeakerPick.showsFace(bob, in: web, me: me), "loose is outside")
        XCTAssertFalse(GroupVoiceSpeakerPick.showsFace(stranger, in: web, me: me), "blocked")
        XCTAssertFalse(GroupVoiceSpeakerPick.showsFace(alice, in: WebGate.Web(own: [me], web: []), me: me),
                       "no web loaded yet: nobody's picture")
    }
}
