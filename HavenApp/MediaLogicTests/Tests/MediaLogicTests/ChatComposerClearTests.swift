import XCTest
@testable import MediaLogic

/// The after-Send re-clear shared by the DM and group message boxes.
final class ChatComposerClearTests: XCTestCase {
    func testKeyboardCommitOfTheSentTextIsCleared() {
        XCTAssertTrue(ChatComposerClear.isLeftover("hello there", sent: "hello there"))
        // A predicted last word committed alone, with the trailing space.
        XCTAssertTrue(ChatComposerClear.isLeftover("there ", sent: "hello there"))
        XCTAssertTrue(ChatComposerClear.isLeftover("\nhello", sent: "hello there"))
    }

    func testNewTypingStays() {
        XCTAssertFalse(ChatComposerClear.isLeftover("next one", sent: "hello there"))
        XCTAssertFalse(ChatComposerClear.isLeftover("hello there!", sent: "hello there"))
    }

    func testEmptyBoxIsNotALeftover() {
        XCTAssertFalse(ChatComposerClear.isLeftover("", sent: "hello"))
        XCTAssertFalse(ChatComposerClear.isLeftover("  \n", sent: "hello"))
    }

    func testDoesNothingOnTheMac() {
        // afterSend is iOS only: on the Mac (where this package runs) it never clears.
        var cleared = false
        ChatComposerClear.afterSend(sent: "hi", read: { "hi" }, clear: { cleared = true })
        let turn = expectation(description: "next main-loop turn")
        DispatchQueue.main.async { turn.fulfill() }
        wait(for: [turn], timeout: 1)
        XCTAssertFalse(cleared)
    }
}
