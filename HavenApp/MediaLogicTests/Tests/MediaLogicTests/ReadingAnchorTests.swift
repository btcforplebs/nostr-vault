import XCTest
@testable import MediaLogic

/// What the thread page holds still while posts, replies and likes load in.
final class ReadingAnchorTests: XCTestCase {
    private typealias Row = ReadingAnchor.Row
    private let screen: CGFloat = 780

    func testTheNoteIsHeldWhileItsTopIsInView() {
        let picked = ReadingAnchor.pick(note: Row(id: "note", top: 350, height: 200),
                                        rows: [Row(id: "above", top: 100, height: 200)], viewportHeight: screen)
        XCTAssertEqual(picked, ReadingAnchor(id: "note", top: 350))
    }

    /// Reading inside a long note: its top is off the screen, the text isn't.
    func testATallNoteIsHeldFromInside() {
        let picked = ReadingAnchor.pick(note: Row(id: "note", top: -900, height: 2000), rows: [], viewportHeight: screen)
        XCTAssertEqual(picked, ReadingAnchor(id: "note", top: -900))
    }

    /// Down in the replies: the first one that starts in the upper half.
    func testAReplyIsHeldOnceTheNoteIsScrolledAway() {
        let picked = ReadingAnchor.pick(note: Row(id: "note", top: -900, height: 800),
                                        rows: [Row(id: "c", top: 400, height: 150), Row(id: "a", top: -80, height: 150),
                                               Row(id: "b", top: 82, height: 150)], viewportHeight: screen)
        XCTAssertEqual(picked, ReadingAnchor(id: "b", top: 82))
    }

    func testATallReplyIsHeldFromInside() {
        let picked = ReadingAnchor.pick(note: nil, rows: [Row(id: "tall", top: -300, height: 1500),
                                                          Row(id: "gone", top: -900, height: 500)], viewportHeight: screen)
        XCTAssertEqual(picked, ReadingAnchor(id: "tall", top: -300))
    }

    func testNothingToHoldBeforeLayout() {
        XCTAssertNil(ReadingAnchor.pick(note: Row(id: "note", top: 10, height: 100), rows: [], viewportHeight: 0))
        XCTAssertNil(ReadingAnchor.pick(note: nil, rows: [], viewportHeight: screen))
    }
}
