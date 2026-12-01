import XCTest
@testable import MediaLogic

final class DMMultiAttachTests: XCTestCase {
    func testRoomCapsAtTen() {
        XCTAssertEqual(DMMultiAttach.room(current: 0, nip04: false), 10)
        XCTAssertEqual(DMMultiAttach.room(current: 7, nip04: false), 3)
        XCTAssertEqual(DMMultiAttach.room(current: 10, nip04: false), 0)
        XCTAssertEqual(DMMultiAttach.room(current: 12, nip04: false), 0)
    }

    func testNip04StaysAtOne() {
        XCTAssertEqual(DMMultiAttach.room(current: 0, nip04: true), 1)
        XCTAssertEqual(DMMultiAttach.room(current: 1, nip04: true), 1, "a new pick replaces the one there")
        XCTAssertEqual(DMMultiAttach.accepted([1, 2, 3], current: 0, nip04: true), [1])
    }

    func testAcceptedKeepsOrderAndCuts() {
        XCTAssertEqual(DMMultiAttach.accepted(Array(1...6), current: 6, nip04: false), [1, 2, 3, 4])
        XCTAssertEqual(DMMultiAttach.accepted(["a", "b"], current: 0, nip04: false), ["a", "b"])
        XCTAssertEqual(DMMultiAttach.accepted([1], current: 10, nip04: false), [])
    }

    func testStampsAlwaysClimb() {
        XCTAssertEqual(DMMultiAttach.nextStamp(now: 100, after: nil), 100)
        XCTAssertEqual(DMMultiAttach.nextStamp(now: 100, after: 100), 101, "same second still sorts below")
        XCTAssertEqual(DMMultiAttach.nextStamp(now: 100, after: 104), 105, "a fast run keeps climbing")
        XCTAssertEqual(DMMultiAttach.nextStamp(now: 200, after: 104), 200, "a slow upload uses the clock")
        var last: Int64? = 50
        var seen: [Int64] = []
        for _ in 0..<10 { let s = DMMultiAttach.nextStamp(now: 50, after: last); seen.append(s); last = s }
        XCTAssertEqual(seen, Array(51...60))
    }

    func testLabel() {
        XCTAssertEqual(DMMultiAttach.label(items: 0, failed: 0), .arrow)
        XCTAssertEqual(DMMultiAttach.label(items: 1, failed: 0), .arrow)
        XCTAssertEqual(DMMultiAttach.label(items: 5, failed: 0), .send(5))
        XCTAssertEqual(DMMultiAttach.label(items: 1, failed: 1), .retry(1))
        XCTAssertEqual(DMMultiAttach.label(items: 3, failed: 2), .send(3), "a new pick next to failures sends all")
    }

    func testProgress() {
        XCTAssertNil(DMMultiAttach.progress(index: 0, of: 1))
        XCTAssertEqual(DMMultiAttach.progress(index: 1, of: 5), "Sending 2 of 5…")
    }
}
