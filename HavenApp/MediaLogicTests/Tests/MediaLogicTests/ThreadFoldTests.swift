import XCTest
@testable import MediaLogic

/// Show fewer keeps the card's end where it is on screen.
final class ThreadFoldTests: XCTestCase {
    /// Where a card that starts 1000 pt down the list is drawn to end.
    private func drawnEnd(_ fold: ThreadFold, open: CGFloat, folded: CGFloat) -> CGFloat? {
        fold.contentTop.map { $0 + 1000 + open + (folded - open) * fold.folded }
    }

    func testTheEndStaysOnEveryFrameOfAFold() throws {
        var fold = ThreadFold(rootId: "a", isOpen: false, height: 1000, contentTop: -1500)
        XCTAssertEqual(fold.contentTop, -1500, "nothing has changed yet")
        fold.laidOut(height: 600)
        for step in stride(from: 0, through: 1.05, by: 0.05) {
            fold.folded = step
            XCTAssertEqual(try XCTUnwrap(drawnEnd(fold, open: 1000, folded: 600)), 500, accuracy: 0.001)
        }
    }

    func testItStaysWhenTheFoldTurnsAround() throws {
        var fold = ThreadFold(rootId: "a", isOpen: false, height: 1000, contentTop: -1500)
        fold.laidOut(height: 600)
        fold.folded = 0.6
        fold.turn(isOpen: true, contentTop: -1260)
        fold.laidOut(height: 1000)
        for step in [0.6, 0.3, 0] {
            fold.folded = step
            XCTAssertEqual(try XCTUnwrap(drawnEnd(fold, open: 1000, folded: 600)), 500, accuracy: 0.001)
        }
    }

    func testShowHoldsNothing() {
        var fold = ThreadFold(rootId: "a", isOpen: true, height: 600, contentTop: -1100)
        fold.laidOut(height: 1000)
        fold.folded = 0.5
        XCTAssertNil(fold.contentTop)
    }

    /// A Show taken back holds the end from where it had got to.
    func testAShowTakenBackHoldsTheEndWhereItIsDrawn() throws {
        var fold = ThreadFold(rootId: "a", isOpen: true, height: 600, contentTop: -1100)
        fold.laidOut(height: 1000)
        fold.folded = 0.5
        fold.turn(isOpen: false, contentTop: -1100)
        fold.laidOut(height: 600)
        for step in [0.5, 0.8, 1] {
            fold.folded = step
            XCTAssertEqual(try XCTUnwrap(drawnEnd(fold, open: 1000, folded: 600)), 700, accuracy: 0.001)
        }
    }
}
