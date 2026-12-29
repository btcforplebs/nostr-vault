import XCTest

/// Overlap 5 of the 2026-12-22 animation audit. The views pull in the
/// whole app and can't be built here, so this reads their source. Overlap 4,
/// the chats' own scrolling, is in ChatPagingWiringTests.
final class MotionOverlapWiringTests: XCTestCase {
    private func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("HavenApp/Views")
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    /// The text from `start` up to the next `end`.
    private func part(_ text: String, from start: String, to end: String) throws -> String {
        let a = try XCTUnwrap(text.range(of: start), start)
        let b = try XCTUnwrap(text.range(of: end, range: a.upperBound..<text.endIndex), end)
        return String(text[a.lowerBound..<b.lowerBound])
    }

    func testClosingTheMediaViewerLeavesThePhotoWhereItIs() throws {
        let root = try source("Feed/FeedView+RootContent.swift")
        let down = try part(root, from: "if galleryDragOffset.height > 120 {", to: "} else if galleryDragOffset.height < -120 {")
        XCTAssertTrue(down.contains("gridMediaViewer = nil"))
        XCTAssertFalse(down.contains("galleryDragOffset = .zero"))
        // A swipe that didn't go far enough still springs back.
        let cancelled = try part(root, from: "openGridMediaNote()\n                            } else {", to: "MediaViewerNoteGrabber")
        XCTAssertTrue(cancelled.contains("withAnimation(Motion.snapBack)"))
        XCTAssertTrue(cancelled.contains("galleryDragOffset = .zero"))

        let grid = try source("Feed/FeedView+MediaGrid.swift")
        let up = try part(grid, from: "func openGridMediaNote()", to: "asyncAfter")
        XCTAssertFalse(up.contains("galleryDragOffset"))
        // The next photo opens centred.
        let open = try part(grid, from: ".onTapGesture {", to: "gridMediaViewer = GridMediaViewerRoute")
        XCTAssertTrue(open.contains("galleryDragOffset = .zero"))
    }
}
