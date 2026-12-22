import XCTest
@testable import MediaLogic

final class TapLandingLineTests: XCTestCase {

    /// 20 pt under the buttons: the bar edge is 10 pt below them.
    func testLineIsTenPointsUnderTheBarEdge() {
        XCTAssertEqual(TapLandingLine.gap, 10)
    }

    /// The anchor puts a zero-height marker `gap` points down, whatever the
    /// viewport: iPhone, iPad, a Mac window.
    func testAnchorLandsOnTheSamePointForEveryViewport() {
        for height: CGFloat in [568, 724, 1180, 1600] {
            let y = TapLandingLine.anchorY(viewportHeight: height)
            XCTAssertEqual(y * height, TapLandingLine.gap, accuracy: 0.001, "viewport \(height)")
        }
    }

    func testAnchorBeforeLayoutIsTheTop() {
        XCTAssertEqual(TapLandingLine.anchorY(viewportHeight: 0), 0)
        XCTAssertEqual(TapLandingLine.anchorY(viewportHeight: 5), 0)
    }

    /// The last row's top can scroll up to the line, however short it is.
    func testBottomRoomLetsTheLastPostReachTheLine() {
        XCTAssertEqual(TapLandingLine.bottomRoom(viewportHeight: 724), 714)
        XCTAssertEqual(TapLandingLine.bottomRoom(viewportHeight: 0), 0)
    }

    /// A long thread under the opened post needs no room: its end is the
    /// end of the scroll, not a screen of nothing (the black page).
    func testNoRoomWhenTheContentBelowFillsTheScreen() {
        XCTAssertEqual(TapLandingLine.bottomRoom(viewportHeight: 724, contentBelowTop: 2000), 0)
        XCTAssertEqual(TapLandingLine.bottomRoom(viewportHeight: 724, contentBelowTop: 714), 0)
    }

    /// A short post near the end gets only what is missing to reach the line.
    func testRoomIsOnlyWhatIsMissing() {
        XCTAssertEqual(TapLandingLine.bottomRoom(viewportHeight: 724, contentBelowTop: 300), 414)
        XCTAssertEqual(TapLandingLine.bottomRoom(viewportHeight: 724, contentBelowTop: 0), 714)
    }

    /// Not measured yet (or a bad measure): the full room, so the landing still works.
    func testUnmeasuredOrNegativeFallsBackToFullRoom() {
        XCTAssertEqual(TapLandingLine.bottomRoom(viewportHeight: 724, contentBelowTop: -50), 714)
        XCTAssertEqual(TapLandingLine.bottomRoom(viewportHeight: 0, contentBelowTop: 300), 0)
    }

    /// The New Posts pill floats over the top of the feed (Logen 12-14: it
    /// covered the opened post's name): the line drops to `gap` under it.
    func testLineDropsUnderAFloatingPill() {
        XCTAssertEqual(TapLandingLine.lineGap(underFloatBottom: 0), 10)
        XCTAssertEqual(TapLandingLine.lineGap(underFloatBottom: 48), 58)
        XCTAssertEqual(TapLandingLine.lineGap(underFloatBottom: -20), 10, "never above the plain line")
        XCTAssertEqual(TapLandingLine.anchorY(viewportHeight: 580, lineGap: 58) * 580, 58, accuracy: 0.001)
    }

    /// The room under the last post keeps the lower line reachable.
    func testRoomFollowsTheLowerLine() {
        XCTAssertEqual(TapLandingLine.bottomRoom(viewportHeight: 724, lineGap: 58), 666)
        XCTAssertEqual(TapLandingLine.bottomRoom(viewportHeight: 724, contentBelowTop: 300, lineGap: 58), 366)
    }

    // MARK: The thread page: a tapped note in the middle

    /// Centring the mark centres a short note, and leaves a tall one's top on
    /// the line instead of off the screen.
    func testTallNoteKeepsItsTopOnTheLine() {
        let cap = TapLandingLine.centre(viewportHeight: 778)
        XCTAssertEqual(cap, 384)
        XCTAssertEqual(cap - min(200 / 2, cap), 284)
        XCTAssertEqual(cap - min(2000 / 2, cap), 0)
        XCTAssertEqual(TapLandingLine.centre(viewportHeight: 0), 0)
    }

    /// Only what the posts above don't fill.
    func testRoomAboveIsOnlyTheShortfall() {
        XCTAssertEqual(TapLandingLine.topRoom(viewportHeight: 778, noteHeight: 200, contentAbove: 104), 180)
        XCTAssertEqual(TapLandingLine.topRoom(viewportHeight: 778, noteHeight: 200, contentAbove: 284), 0)
        XCTAssertEqual(TapLandingLine.topRoom(viewportHeight: 778, noteHeight: 200, contentAbove: 3000), 0)
        XCTAssertEqual(TapLandingLine.topRoom(viewportHeight: 778, noteHeight: 2000, contentAbove: 0), 0)
        XCTAssertEqual(TapLandingLine.topRoom(viewportHeight: 0, noteHeight: 200, contentAbove: 0), 0)
    }

    /// 0 is the line, 0.5 the middle between it and the bottom edge, and a
    /// mark above the screen gets a negative anchor.
    func testThreadPageAnchorsCountFromTheLine() {
        XCTAssertEqual(TapLandingLine.scrollAnchorY(top: 10, viewportHeight: 778), 0)
        XCTAssertEqual(TapLandingLine.scrollAnchorY(top: 394, viewportHeight: 778), 0.5)
        XCTAssertEqual(TapLandingLine.scrollAnchorY(top: -758, viewportHeight: 778), -1)
        XCTAssertEqual(TapLandingLine.scrollAnchorY(top: 100, viewportHeight: 5), 0)
    }
}
