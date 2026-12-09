import XCTest
@testable import MediaLogic

/// Who the "in a room" bar names as talking, with faces (Logen 1ec19747):
/// the SPEAKER pick leads, others stay for the pick's hold, never you, no
/// stranger's face, and the line reads naturally for 1, 2, 3 and more.
final class GroupVoiceTalkersTests: XCTestCase {
    private let me = String(repeating: "c", count: 64)
    private let alice = String(repeating: "a", count: 64)
    private let bob = String(repeating: "b", count: 64)
    private let dan = String(repeating: "d", count: 64)
    private let stranger = String(repeating: "e", count: 64)
    private let t0 = Date(timeIntervalSince1970: 1_000_000)
    private var room: Set<String> { [alice, bob, dan, stranger] }
    private let shows: (String) -> Bool = { $0 != String(repeating: "e", count: 64) }

    private func step(_ t: GroupVoiceTalkers, _ speaking: [String], at s: TimeInterval,
                      room: Set<String>? = nil) -> GroupVoiceTalkers {
        t.next(speaking: speaking, inRoom: room ?? self.room, me: me,
               showsFace: shows, now: t0.addingTimeInterval(s))
    }

    private func name(_ pk: String) -> String {
        [alice: "Alice", bob: "Bob", dan: "Dan", stranger: "Eve"][pk] ?? "?"
    }

    func testNobodyTalkingSaysNothing() {
        let t = step(GroupVoiceTalkers(), [], at: 0)
        XCTAssertEqual(t.talkers, [])
        XCTAssertNil(t.line(name: name))
        XCTAssertNil(t.deadline)
    }

    func testOneTalker() {
        let t = step(GroupVoiceTalkers(), [alice], at: 0)
        XCTAssertEqual(t.talkers, [alice])
        XCTAssertEqual(t.faces(showsFace: shows), [alice])
        XCTAssertEqual(t.line(name: name), "Alice is talking")
    }

    func testYourOwnVoiceIsNeverNamed() {
        let t = step(GroupVoiceTalkers(), [me, alice], at: 0)
        XCTAssertEqual(t.talkers, [alice])
        XCTAssertNil(step(GroupVoiceTalkers(), [me], at: 0).line(name: name))
    }

    func testLeadIsTheFoldedCirclesFaceSoTheyAgree() {
        // Bob is loudest but Alice started first: the circle's pick keeps
        // Alice (sticky), and so does the bar's first face.
        var t = step(GroupVoiceTalkers(), [alice], at: 0)
        t = step(t, [bob, alice], at: 0.5)
        XCTAssertEqual(t.pick.shown, alice)
        XCTAssertEqual(t.talkers, [alice, bob])
        XCTAssertEqual(t.line(name: name), "Alice and Bob are talking")
    }

    func testBreathsDontFlickerTheLine() {
        var t = step(GroupVoiceTalkers(), [alice, bob], at: 0)
        t = step(t, [alice], at: 0.4) // Bob takes a breath
        XCTAssertEqual(t.talkers, [alice, bob])
        t = step(t, [alice], at: 1.9)
        XCTAssertEqual(t.talkers, [alice, bob])
        t = step(t, [alice], at: 2.0) // quiet for the whole hold
        XCTAssertEqual(t.talkers, [alice])
    }

    func testOrderStaysWhileTakingTurns() {
        var t = step(GroupVoiceTalkers(), [alice], at: 0)
        t = step(t, [bob], at: 0.2)
        t = step(t, [dan, bob], at: 0.4)
        t = step(t, [dan], at: 0.6)
        XCTAssertEqual(t.talkers, [alice, bob, dan])
        XCTAssertEqual(t.line(name: name), "Alice, Bob and Dan are talking")
    }

    func testMoreThanThreeCountsTheRest() {
        let t = step(GroupVoiceTalkers(), [alice, bob, dan, stranger], at: 0)
        XCTAssertEqual(t.line(name: name), "Alice, Bob and 2 others are talking")
        XCTAssertEqual(t.faces(showsFace: shows).count, 3)
    }

    func testShortLineFitsTheBar() {
        let two = step(GroupVoiceTalkers(), [alice, bob], at: 0)
        XCTAssertEqual(two.line(name: name, short: true), "Alice and Bob are talking")
        let three = step(GroupVoiceTalkers(), [alice, bob, dan], at: 0)
        XCTAssertEqual(three.line(name: name, short: true), "Alice and 2 others are talking")
    }

    func testStrangerIsNamedButGetsNoFace() {
        let t = step(GroupVoiceTalkers(), [stranger], at: 0)
        XCTAssertNil(t.pick.shown) // the circle keeps the group picture
        XCTAssertEqual(t.line(name: name), "Eve is talking")
        XCTAssertEqual(t.faces(showsFace: shows), [])
    }

    func testFacesCapAtThreeAndSkipStrangers() {
        let t = step(GroupVoiceTalkers(), [stranger, alice, bob, dan], at: 0)
        XCTAssertEqual(t.faces(showsFace: shows), [alice, bob, dan])
    }

    func testLeavingTheRoomDropsThemAtOnce() {
        var t = step(GroupVoiceTalkers(), [alice, bob], at: 0)
        t = step(t, [alice], at: 0.3, room: [alice])
        XCTAssertEqual(t.talkers, [alice])
    }

    func testDeadlineIsTheNextExpiry() {
        var t = step(GroupVoiceTalkers(), [alice, bob], at: 0)
        t = step(t, [alice], at: 0.5)
        XCTAssertEqual(t.deadline, t0.addingTimeInterval(GroupVoiceSpeakerPick.hold))
        // At the deadline Bob drops with nothing else changing.
        t = step(t, [alice], at: 2.0)
        XCTAssertEqual(t.talkers, [alice])
    }

    func testEveryoneQuietEmptiesOnceTheHoldEnds() {
        var t = step(GroupVoiceTalkers(), [alice], at: 0)
        t = step(t, [], at: 1.0)
        XCTAssertEqual(t.line(name: name), "Alice is talking")
        t = step(t, [], at: 3.0)
        XCTAssertNil(t.line(name: name))
        XCTAssertNil(t.deadline)
    }
}
