import XCTest
@testable import MediaLogic

/// Show fewer keeps the card's end where it is on screen.
final class ThreadFoldTests: XCTestCase {
    /// Where the end is drawn when its mark is put at `markY`.
    private func drawnY(_ fold: ThreadFold, laidOutAt end: CGFloat, open: CGFloat, folded: CGFloat) -> CGFloat? {
        fold.markY.map { $0 - end + open + (folded - open) * fold.folded }
    }

    func testTheEndStaysOnEveryFrameOfAFold() throws {
        var fold = ThreadFold(rootId: "a", isOpen: false, end: 2000, contentTop: -1500)
        XCTAssertEqual(fold.markY, 500, "nothing has changed yet")
        fold.laidOut(end: 1600)
        for step in stride(from: 0, through: 1.05, by: 0.05) {
            fold.folded = step
            XCTAssertEqual(try XCTUnwrap(drawnY(fold, laidOutAt: 1600, open: 2000, folded: 1600)), 500, accuracy: 0.001)
        }
    }

    func testItStaysWhenTheFoldTurnsAround() throws {
        var fold = ThreadFold(rootId: "a", isOpen: false, end: 2000, contentTop: -1500)
        fold.laidOut(end: 1600)
        fold.folded = 0.6
        fold.turn(isOpen: true, contentTop: -1260)
        fold.laidOut(end: 2000)
        for step in [0.6, 0.3, 0] {
            fold.folded = step
            XCTAssertEqual(try XCTUnwrap(drawnY(fold, laidOutAt: 2000, open: 2000, folded: 1600)), 500, accuracy: 0.001)
        }
    }

    func testShowHoldsNothing() {
        var fold = ThreadFold(rootId: "a", isOpen: true, end: 1600, contentTop: -1100)
        fold.laidOut(end: 2000)
        fold.folded = 0.5
        XCTAssertNil(fold.markY)
    }

    /// A Show taken back holds the end from where it had got to.
    func testAShowTakenBackHoldsTheEndWhereItIsDrawn() throws {
        var fold = ThreadFold(rootId: "a", isOpen: true, end: 1600, contentTop: -1100)
        fold.laidOut(end: 2000)
        fold.folded = 0.5
        fold.turn(isOpen: false, contentTop: -1100)
        fold.laidOut(end: 1600)
        for step in [0.5, 0.8, 1] {
            fold.folded = step
            XCTAssertEqual(try XCTUnwrap(drawnY(fold, laidOutAt: 1600, open: 2000, folded: 1600)), 700, accuracy: 0.001)
        }
    }
}
