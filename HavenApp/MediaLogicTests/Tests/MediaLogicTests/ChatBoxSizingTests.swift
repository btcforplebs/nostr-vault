import XCTest
@testable import MediaLogic

/// The DM and group message box: grows to 5 lines, then scrolls with the
/// caret kept in view.
final class ChatBoxSizingTests: XCTestCase {
    let line: CGFloat = 18

    func testGrowsFromOneLineToFiveThenStops() {
        XCTAssertEqual(ChatBoxSizing.height(fitted: 0, lineHeight: line, maxLines: 5), 18)
        XCTAssertEqual(ChatBoxSizing.height(fitted: 54, lineHeight: line, maxLines: 5), 54)
        XCTAssertEqual(ChatBoxSizing.height(fitted: 90, lineHeight: line, maxLines: 5), 90)
        XCTAssertEqual(ChatBoxSizing.height(fitted: 400, lineHeight: line, maxLines: 5), 90)
    }

    func testStaysAtTopWhileTheTextFits() {
        // Box just grew to 3 lines but was scrolled one line by the old height.
        XCTAssertEqual(ChatBoxSizing.offsetY(current: 18, caretMinY: 36, caretMaxY: 54,
                                             visibleHeight: 54, contentHeight: 54), 0)
    }

    func testTypingPastFiveLinesFollowsTheCaret() {
        // 8 lines, caret on the last one, box shows 5.
        XCTAssertEqual(ChatBoxSizing.offsetY(current: 0, caretMinY: 126, caretMaxY: 144,
                                             visibleHeight: 90, contentHeight: 144), 54)
    }

    func testCaretOnANewEmptyLineBeforeContentCatchesUp() {
        // Return pressed on line 6: caret is on line 7, contentSize still 6 lines.
        XCTAssertEqual(ChatBoxSizing.offsetY(current: 18, caretMinY: 108, caretMaxY: 126,
                                             visibleHeight: 90, contentHeight: 108), 36)
    }

    func testMovingTheCaretUpScrollsBackOnlyAsFarAsNeeded() {
        XCTAssertEqual(ChatBoxSizing.offsetY(current: 54, caretMinY: 36, caretMaxY: 54,
                                             visibleHeight: 90, contentHeight: 144), 36)
        // Caret already visible: no jump.
        XCTAssertEqual(ChatBoxSizing.offsetY(current: 54, caretMinY: 72, caretMaxY: 90,
                                             visibleHeight: 90, contentHeight: 144), 54)
    }
}
