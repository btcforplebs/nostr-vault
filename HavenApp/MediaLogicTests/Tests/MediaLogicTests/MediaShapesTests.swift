import XCTest
@testable import MediaLogic

/// An opened post's pictures don't change shape while it is open.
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
        XCTAssertEqual(HeldMediaShapes().ratio(for: url, known: .infinity), HeldMediaShapes.unknown)
    }

    @MainActor func testSeenShapesIgnoreNonsense() {
        let shapes = MediaShapes()
        shapes[url] = 1.5
        shapes[url] = 0
        shapes[url] = nil
        XCTAssertEqual(shapes[url], 1.5)
    }
}
