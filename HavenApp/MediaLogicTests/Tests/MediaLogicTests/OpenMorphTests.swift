import XCTest
@testable import MediaLogic

/// A line's text and picture growing into the opened post's.
final class OpenMorphTests: XCTestCase {
    private let start = CGRect(x: 280, y: 8, width: 80, height: 57)
    private let end = CGRect(x: 14, y: 120, width: 340, height: 243)

    /// The first frame is the line's own, so nothing jumps under the finger.
    func testStartsExactlyAsTheLineWasDrawn() {
        let scale = OpenMorphMath.pictureScale(from: start.size, to: end.size, progress: 0)
        XCTAssertEqual(end.width * scale, 80, accuracy: 0.5)
        let offset = OpenMorphMath.offset(from: CGPoint(x: start.midX, y: start.midY),
                                          to: CGPoint(x: end.midX, y: end.midY), progress: 0)
        XCTAssertEqual(end.midX + offset.width, start.midX)
        XCTAssertEqual(end.midY + offset.height, start.midY)
        XCTAssertEqual(OpenMorphMath.textScale(line: 13, post: 17, progress: 0), 13.0 / 17)
    }

    /// The last frame is the laid-out post: no late resize when it ends.
    func testEndsExactlyAsThePostIsLaidOut() {
        XCTAssertEqual(OpenMorphMath.pictureScale(from: start.size, to: end.size, progress: 1), 1)
        XCTAssertEqual(OpenMorphMath.textScale(line: 13, post: 17, progress: 1), 1)
        XCTAssertEqual(OpenMorphMath.offset(from: start.origin, to: end.origin, progress: 1), .zero)
        XCTAssertEqual(OpenMorphMath.height(from: 80, to: 460, progress: 1), 460)
    }

    /// It only ever grows, and a spring's overshoot doesn't take it past.
    func testNeverShrinksAndNeverOvershoots() {
        var last: CGFloat = 0
        for step in 0...20 {
            let scale = OpenMorphMath.pictureScale(from: start.size, to: end.size, progress: Double(step) / 20)
            XCTAssertGreaterThanOrEqual(scale, last)
            last = scale
        }
        XCTAssertEqual(OpenMorphMath.pictureScale(from: start.size, to: end.size, progress: 1.1), 1)
        XCTAssertEqual(OpenMorphMath.pictureScale(from: end.size, to: start.size, progress: 0), 1)
        XCTAssertEqual(OpenMorphMath.height(from: 500, to: 200, progress: 0), 200)
    }

    /// In place, the line's text is gone only once the post's is all there.
    func testTextIsNeverBlank() {
        for step in 0...20 {
            let p = Double(step) / 20
            let seen = OpenMorphMath.postOpacity(progress: p) + OpenMorphMath.lineOpacity(progress: 1 - p)
            XCTAssertGreaterThanOrEqual(seen, 1 - 0.0001, "at \(p)")
        }
    }

    /// The leaving line keeps measuring itself in the layout it leaves for;
    /// the post must start from where the finger was.
    func testTapKeepsWhereTheLineWas() {
        let frames = OpenMorphFrames()
        frames.write(start, \.picture, of: "a")
        frames.write(start, \.text, of: "a", textSize: 13)
        frames.tapped("a")
        frames.write(end, \.picture, of: "a")
        XCTAssertEqual(frames.starts["a"]?.picture, start)
        XCTAssertEqual(frames.starts["a"]?.textSize, 13)
        XCTAssertEqual(frames.tappedId, "a")
    }

    /// A full row's text and picture have their size already: it only moves.
    func testFullRowKeepsOnlyItsPlace() {
        let frames = OpenMorphFrames()
        frames.write(start, \.text, of: "a")
        frames.write(end, \.row, of: "a")
        frames.tapped("a", asLine: false)
        XCTAssertNil(frames.starts["a"]?.text)
        XCTAssertEqual(frames.starts["a"]?.row, end)
    }

    func testForgottenPostStartsFromNowhere() {
        let frames = OpenMorphFrames()
        frames.write(end, \.row, of: "a")
        frames.tapped("a")
        frames.forget("a")
        XCTAssertNil(frames.starts["a"])
        XCTAssertNil(frames.tappedId)
    }
}
