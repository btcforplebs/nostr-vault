import XCTest
@testable import MediaLogic

private struct Note: ThreadGroupable {
    let id: String
    let parentEventId: String?
    let authorPubkey = "alice"
    let createdAt = Date(timeIntervalSince1970: 1)
    let tags: [[String]] = []
}

/// An open post's pictures keep their shape when its thread's card is rebuilt.
@MainActor
final class OpenPostShapesTests: XCTestCase {
    private let url = URL(string: "https://example.com/a")!

    /// The case that moved: a missing parent arrives and names another root.
    /// The card is keyed by the root, so it is built anew.
    func testOpenPostKeepsItsShapesWhenAParentArrives() {
        let reply = Note(id: "reply", parentEventId: "parent")
        let parent = Note(id: "parent", parentEventId: "grandparent")
        let shapes = OpenPostShapes()

        let before = FeedThreadGrouping.build(notes: [reply])
        shapes.opened("reply")
        XCTAssertEqual(shapes.shapes(for: "reply").ratio(for: url, known: nil), HeldMediaShapes.unknown)

        // The picture lands, then the parent.
        let after = FeedThreadGrouping.build(notes: [reply]) { $0 == "parent" ? parent : nil }
        XCTAssertNotEqual(before[0].id, after[0].id)
        XCTAssertTrue(after[0].entries.contains { $0.id == "reply" })
        XCTAssertEqual(shapes.shapes(for: "reply").ratio(for: url, known: 0.5), HeldMediaShapes.unknown)
    }

    func testClosingLetsTheShapesGo() {
        let shapes = OpenPostShapes()
        _ = shapes.shapes(for: "a").ratio(for: url, known: nil)
        shapes.opened("a")
        shapes.opened(nil)
        XCTAssertEqual(shapes.shapes(for: "a").ratio(for: url, known: 0.5), 0.5)
    }

    /// A link with no file type waited in a picture's box: that is kept and
    /// let go with the shapes, for that link only.
    func testWaitingForTheTypeIsKeptUntilThePostCloses() {
        let shapes = OpenPostShapes()
        shapes.opened("a")
        shapes.shapes(for: "a").waitForType(of: url)
        XCTAssertTrue(shapes.shapes(for: "a").waitedForType(of: url))
        XCTAssertFalse(shapes.shapes(for: "a").waitedForType(of: URL(string: "https://example.com/b")!))
        shapes.opened(nil)
        XCTAssertFalse(shapes.shapes(for: "a").waitedForType(of: url))
    }

    /// The list draws the newly opened post before it is told which one is open.
    func testOpeningAnotherPostKeepsOnlyItsShapes() {
        let shapes = OpenPostShapes()
        _ = shapes.shapes(for: "a").ratio(for: url, known: nil)
        _ = shapes.shapes(for: "b").ratio(for: url, known: 2)
        shapes.opened("b")
        XCTAssertEqual(shapes.shapes(for: "b").ratio(for: url, known: 0.5), 2)
        XCTAssertEqual(shapes.shapes(for: "a").ratio(for: url, known: 0.5), 0.5)
    }
}
