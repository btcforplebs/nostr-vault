import XCTest
@testable import MediaLogic

/// Ted, 2026-12-27: after five quick messages the open chat stopped following.
/// The end going off screen is the reader leaving only when the messages moved.
final class ChatEndWatchTests: XCTestCase {
    private func atRest() -> ChatEndWatch {
        var w = ChatEndWatch()
        w.settled(["a": 100, "b": 300, "c": 500])
        return w
    }

    func testGrowingBelowIsNotLeaving() {
        XCTAssertEqual(atRest().why(["a": 100, "b": 300, "c": 500, "d": 900]), .grew)
        XCTAssertEqual(atRest().why(["a": 100, "b": 480, "c": 700]), .grew, "a photo in the first one loaded")
    }

    func testScrollingUpIsLeaving() {
        XCTAssertEqual(atRest().why(["a": 190, "b": 390, "c": 590]), .left)
        XCTAssertEqual(atRest().why(["a": 120, "b": 320, "c": 520]), .nudged, "never pulled back against the hand")
        XCTAssertEqual(atRest().why(["x": 10, "y": 200]), .left, "a fling past all of them")
    }

    func testOnItsWayDownNothingIsLeaving() {
        var w = atRest()
        w.heads()
        XCTAssertEqual(w.why(["a": -900, "x": 100]), .heading)
        w.stops()
        XCTAssertEqual(w.why(["x": 100]), .left, "the finger took over")
        XCTAssertEqual(ChatEndWatch().why([:]), .heading, "still opening")
    }

    // MARK: - The message being read stays where it is

    private func frame(_ y: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: 0, y: y, width: 300, height: h) }

    func testHoldsTheFirstWholeMessageOnScreen() {
        let rows = ["a": frame(-150, 100), "b": frame(-20, 100), "c": frame(90, 60), "d": frame(560, 90)]
        XCTAssertEqual(ChatHoldPlace.anchor(rows, height: 600, among: ["a", "b", "c", "d"]), "c")
        XCTAssertEqual(ChatHoldPlace.anchor(rows, height: 600, among: ["a", "b", "d"]), "b", "c was deleted")
        XCTAssertNil(ChatHoldPlace.anchor(rows, height: 600, among: ["a"]))
    }

    func testTheFractionPutsItBack() {
        for (y, h) in [(90.0, 60.0), (-20, 100), (-200, 900), (560, 90)] {
            let f = ChatHoldPlace.fraction(frame(y, h), height: 600)
            // What scrollTo does: the message's fraction meets the chat's.
            XCTAssertEqual(f * 600 - f * h, y, accuracy: 0.001)
        }
        XCTAssertEqual(ChatHoldPlace.fraction(frame(0, 600), height: 600), 0)
    }
}
