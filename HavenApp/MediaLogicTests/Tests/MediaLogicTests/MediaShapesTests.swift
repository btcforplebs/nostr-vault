import XCTest
@testable import MediaLogic

/// Pictures don't change shape while they are on screen.
final class MediaShapesTests: XCTestCase {
    private let url = URL(string: "https://example.com/a")!

    func testKnownShapeIsKept() {
        let held = HeldMediaShapes()
        XCTAssertEqual(held.ratio(for: url, known: 0.75), 0.75)
        XCTAssertEqual(held.ratio(for: url, known: 1.5), 0.75)
        XCTAssertEqual(held.ratio(for: url, known: nil), 0.75)
    }

    /// The case that resized late: nothing known at the tap, then it loads.
    func testUnknownShapeDoesNotChangeWhenThePictureLands() {
        let held = HeldMediaShapes()
        XCTAssertEqual(held.ratio(for: url, known: nil), HeldMediaShapes.unknown)
        XCTAssertEqual(held.ratio(for: url, known: 0.5), HeldMediaShapes.unknown)
    }

    func testNonsenseShapesAreNotKept() {
        XCTAssertEqual(HeldMediaShapes().ratio(for: url, known: 0), HeldMediaShapes.unknown)
        for nonsense: CGFloat in [.infinity, .nan, -1, 100_000, 40, 1e-300, 0.001] {
            XCTAssertEqual(HeldMediaShapes().ratio(for: url, known: nonsense), HeldMediaShapes.unknown, "\(nonsense)")
        }
        for real: CGFloat in [0.05, 9.0 / 16, 4, 10] {
            XCTAssertEqual(HeldMediaShapes().ratio(for: url, known: real), real)
        }
    }

    @MainActor func testSeenShapesIgnoreNonsense() {
        let shapes = MediaShapes()
        shapes[url] = 1.5
        shapes[url] = 0
        shapes[url] = nil
        XCTAssertEqual(shapes[url], 1.5)
    }

    /// What is known is looked up once, for the first draw.
    func testKnownShapeIsAskedForOnce() {
        let held = HeldMediaShapes()
        var asked = 0
        func known() -> CGFloat? { asked += 1; return 2 }
        for _ in 0..<3 { XCTAssertEqual(held.ratio(for: url, known: known()), 2) }
        XCTAssertEqual(asked, 1)
    }

    /// Unknown now, its own shape the next time the row is drawn fresh.
    @MainActor func testNextFreshDrawHasThePicturesOwnShape() {
        let shapes = MediaShapes()
        let onScreen = HeldMediaShapes()
        XCTAssertEqual(onScreen.ratio(for: url, known: shapes[url]), HeldMediaShapes.unknown)
        shapes[url] = 0.5
        XCTAssertEqual(onScreen.ratio(for: url, known: shapes[url]), HeldMediaShapes.unknown)
        XCTAssertEqual(HeldMediaShapes().ratio(for: url, known: shapes[url]), 0.5)
    }

    func testTapAreaIsThePictureNotTheBox() {
        let box = CGRect(x: 0, y: 0, width: 400, height: 300)
        let tall = FittedPictureShape(ratio: 0.5).path(in: box)
        XCTAssertEqual(tall.boundingRect, CGRect(x: 125, y: 0, width: 150, height: 300))
        XCTAssertEqual(FittedPictureShape(ratio: 4).path(in: box).boundingRect, CGRect(x: 0, y: 100, width: 400, height: 100))
        XCTAssertEqual(FittedPictureShape(ratio: nil).path(in: box).boundingRect, box)
    }
}
