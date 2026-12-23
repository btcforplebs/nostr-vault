import XCTest
@testable import MediaLogic

/// A line opening into its post, and closing: nothing travels but the card.
final class OpenSwapTests: XCTestCase {
    private let steps = stride(from: 0.0, through: 1.0, by: 0.05)

    /// The picture is all there before the card has opened a quarter of the
    /// way, so its place is never an empty hole.
    func testThePictureIsThereBeforeItsPlaceShows() {
        XCTAssertEqual(OpenSwapMath.pictureOpacity(arrival: 0), 0)
        XCTAssertEqual(OpenSwapMath.pictureOpacity(arrival: 0.25), 1)
        for step in steps where step >= 0.25 { XCTAssertEqual(OpenSwapMath.pictureOpacity(arrival: step), 1) }
    }

    /// Closing, it stays until the card has closed over most of its place.
    func testTheClosingPictureStaysUntilItIsCovered() {
        for step in steps where step >= 0.25 { XCTAssertEqual(OpenSwapMath.pictureOpacity(arrival: 1, departure: step), 1) }
        XCTAssertEqual(OpenSwapMath.pictureOpacity(arrival: 1, departure: 0), 0)
    }

    /// Leaving shows on the first frame; a post tapped again while it closes
    /// is whole again at once.
    func testAPostTappedAgainWhileItClosesIsBackAtOnce() {
        XCTAssertLessThan(OpenSwapMath.departure(1, isLeaving: true), 1)
        XCTAssertEqual(OpenSwapMath.departure(0.4, isLeaving: true), 0.4)
        for step in steps { XCTAssertEqual(OpenSwapMath.departure(step, isLeaving: false), 1) }
    }

    /// Old rows are gone before new ones show in the same place.
    func testRowsTakeTurns() {
        for step in steps {
            let going = OpenSwapMath.goingOpacity(departure: 1 - step), coming = OpenSwapMath.comingOpacity(arrival: step)
            XCTAssertEqual(min(going, coming), 0, accuracy: 0.0001, "at \(step)")
        }
        XCTAssertEqual(OpenSwapMath.goingOpacity(departure: 1), 1)
        XCTAssertEqual(OpenSwapMath.comingOpacity(arrival: 1), 1)
    }

    /// The tapped note starts where its row was, only ever comes closer, and
    /// a spring's overshoot doesn't take it past its place.
    func testTheRiseNeverPassesItsPlace() {
        XCTAssertEqual(OpenSwapMath.rise(from: 600, to: 200, progress: 0), 400)
        var last: CGFloat = 401
        for step in steps {
            let rise = OpenSwapMath.rise(from: 600, to: 200, progress: step)
            XCTAssertLessThan(rise, last)
            last = rise
        }
        XCTAssertEqual(OpenSwapMath.rise(from: 600, to: 200, progress: 1.1), 0)
    }

    func testTheCardOnlyGrows() {
        XCTAssertEqual(OpenSwapMath.height(from: 80, to: 460, progress: 0), 80)
        XCTAssertEqual(OpenSwapMath.height(from: 80, to: 460, progress: 1), 460)
        XCTAssertEqual(OpenSwapMath.height(from: 80, to: 460, progress: 1.1), 460)
        XCTAssertEqual(OpenSwapMath.height(from: 500, to: 200, progress: 0), 200)
    }

    /// The leaving row keeps measuring itself in the layout it leaves for;
    /// the note must start from where the finger was.
    func testTapKeepsWhereTheRowWas() {
        let frames = TappedRowFrames()
        let start = CGRect(x: 12, y: 600, width: 360, height: 80)
        frames.write(start, of: "a")
        frames.tapped("a")
        frames.write(.zero, of: "a")
        XCTAssertEqual(frames.starts["a"], start)
        XCTAssertEqual(frames.tappedId, "a")
        frames.forget("a")
        XCTAssertNil(frames.starts["a"])
        XCTAssertNil(frames.tappedId)
    }
}
