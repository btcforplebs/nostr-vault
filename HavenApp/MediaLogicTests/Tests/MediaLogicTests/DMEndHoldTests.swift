import XCTest
@testable import MediaLogic

/// The newest message stays above the keyboard when you are at the bottom of
/// a private chat; reading older messages, nothing moves.
final class DMEndHoldTests: XCTestCase {
    private func chat(markerY: CGFloat, height: CGFloat = 600) -> DMEndHold {
        var hold = DMEndHold()
        _ = hold.resized(to: height)
        hold.moved(markerY: markerY, height: height)
        return hold
    }

    func testAtTheEndTheKeyboardBringsTheEndBack() {
        var hold = chat(markerY: 584)
        XCTAssertTrue(hold.resized(to: 300))
        XCTAssertTrue(hold.isAtEnd)
    }

    func testReadingOlderNothingMoves() {
        var hold = chat(markerY: 2400)
        XCTAssertFalse(hold.resized(to: 300))
        XCTAssertFalse(hold.isAtEnd)
    }

    /// The marker's report can come before the height's in the same update:
    /// measured in the shorter box, the end looks far away.
    func testMarkerReportedFirstDoesNotHideThatYouWereAtTheEnd() {
        var hold = chat(markerY: 584)
        hold.moved(markerY: 583, height: 300)
        XCTAssertTrue(hold.resized(to: 300))
    }

    func testOpeningAndClosingTheKeyboard() {
        var hold = chat(markerY: 584)
        XCTAssertTrue(hold.resized(to: 300))
        hold.moved(markerY: 284, height: 300)
        XCTAssertFalse(hold.resized(to: 600), "getting taller, the list stays at its end by itself")
        XCTAssertTrue(hold.isAtEnd)
        XCTAssertTrue(hold.resized(to: 300), "and the next time it opens")
    }

    func testDraggingTheKeyboardDownNeverScrolls() {
        var hold = chat(markerY: 284, height: 300)
        for height in stride(from: 310, through: 600, by: 10) {
            hold.moved(markerY: CGFloat(height) - 16, height: CGFloat(height))
            XCTAssertFalse(hold.resized(to: CGFloat(height)))
        }
        XCTAssertTrue(hold.isAtEnd)
    }

    func testScrollingUpWithTheKeyboardOpenLetsGo() {
        var hold = chat(markerY: 584)
        XCTAssertTrue(hold.resized(to: 300))
        hold.moved(markerY: 900, height: 300)
        XCTAssertFalse(hold.resized(to: 260), "a taller message box leaves an older message where it is")
    }

    func testFirstMeasureAndEmptyBoxNeverScroll() {
        var hold = DMEndHold()
        XCTAssertFalse(hold.resized(to: 0))
        XCTAssertFalse(hold.resized(to: 600))
        XCTAssertFalse(hold.resized(to: 0))
        XCTAssertFalse(hold.resized(to: 600))
    }

    /// The shorter box can push the end out of the drawn part, before or
    /// after its height is reported.
    func testTheKeyboardHidingTheEndIsNotLeavingIt() {
        var before = chat(markerY: 584)
        before.leftEnd(height: 300)
        XCTAssertTrue(before.resized(to: 300))
        var after = chat(markerY: 584)
        XCTAssertTrue(after.resized(to: 300))
        after.leftEnd(height: 300)
        XCTAssertTrue(after.resized(to: 260), "the keyboard's second step (its suggestion bar)")
    }

    func testEndTooFarToDraw() {
        var hold = chat(markerY: 584)
        hold.leftEnd(height: 600)
        XCTAssertFalse(hold.resized(to: 300))
        hold.headsToEnd()
        XCTAssertTrue(hold.resized(to: 200), "a message you just sent brings you back")
    }
}
