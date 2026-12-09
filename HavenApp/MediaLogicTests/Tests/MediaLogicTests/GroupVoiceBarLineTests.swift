import XCTest
@testable import MediaLogic

/// The Join bar's second line: no 39004 (or an empty one) is not an empty
/// room, because pyramid never publishes one. Web twin: #2982.
final class GroupVoiceBarLineTests: XCTestCase {
    private let a = GroupRef(relayURL: "wss://pyramid.fiatjaf.com", groupId: "Tnq7x2ZTgrPZWFrC")
    private let b = GroupRef(relayURL: "wss://pyramid.fiatjaf.com", groupId: "OtherGroup1")
    private let alice = String(repeating: "a", count: 64)
    private let bob = String(repeating: "b", count: 64)

    func testNo39004SaysNothingButVoiceRoom() {
        let line = GroupVoiceSession().barLine(for: a, people: [])
        XCTAssertNil(line)
        XCTAssertNotEqual(line, "Nobody here yet")
    }

    func testListedPeopleAreCounted() {
        XCTAssertEqual(GroupVoiceSession().barLine(for: a, people: [alice, bob]), "2 in the room")
    }

    func testInAnotherRoomStillJustVoiceRoom() {
        var s = GroupVoiceSession()
        let n = s.beginJoin(b)
        s.connected(attempt: n, canPublish: true)
        s.setMuted(false) // joins muted; unmute to talk
        XCTAssertNil(s.barLine(for: a, people: []))
    }

    func testInThisRoom() {
        var s = GroupVoiceSession()
        let n = s.beginJoin(a)
        XCTAssertEqual(s.barLine(for: a, people: []), "Joining…")
        s.connected(attempt: n, canPublish: true)
        s.setMuted(false) // joins muted; unmute to talk
        XCTAssertEqual(s.barLine(for: a, people: [alice, bob]), "You're in · 2 here")
    }

    func testListenOnlyInThisRoom() {
        var s = GroupVoiceSession()
        let n = s.beginJoin(a)
        s.connected(attempt: n, canPublish: false)
        XCTAssertEqual(s.barLine(for: a, people: [alice]), "You're listening")
    }
}
