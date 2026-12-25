import XCTest

/// Small fixes inside views, read from their source: the diVine sheet and the
/// photo viewers.
final class MediaViewerFixesTests: XCTestCase {
    /// The wait for diVine's relay starts after signing, however long that takes.
    func testTheDivineDeadlineStartsOnceSigned() throws {
        let post = try body(of: "private func post()", in: "Views/DivineComposeView.swift")
        let signed = try XCTUnwrap(post.range(of: "let event = try await ModePostPublisher.publish("))
        let deadline = try XCTUnwrap(post.range(of: "divineRelayDeadline"))
        XCTAssertLessThan(signed.lowerBound, deadline.lowerBound)
        XCTAssertEqual(post.components(separatedBy: "divineRelayDeadline").count, 2)
    }

    func testArrowKeysStayWithTheNotesSheet() throws {
        let keys = try body(of: "func installKeyMonitor()", in: "Views/MediaGallery/MediaGalleryViewer.swift")
        let guarded = try XCTUnwrap(keys.range(of: "if showingMediaNotes, [123, 124, 126].contains(event.keyCode) { return event }"))
        let moves = try XCTUnwrap(keys.range(of: "navigateMedia(direction: -1)"))
        XCTAssertLessThan(guarded.lowerBound, moves.lowerBound)
    }

    /// Every place that puts the photo back also forgets where it was panned to.
    func testAPhotoPutBackForgetsItsLastPan() throws {
        let lines = try source("Views/MediaViewer/FeedMediaViewer.swift").components(separatedBy: "\n")
        let resets = lines.indices.filter { lines[$0].trimmingCharacters(in: .whitespaces) == "offset = .zero" }
        XCTAssertGreaterThanOrEqual(resets.count, 3)
        for i in resets {
            XCTAssertTrue(lines[i...min(i + 4, lines.count - 1)].contains { $0.contains("lastOffset = .zero") }, "line \(i + 1)")
        }
    }

    func testTheCopyBannerClosesItself() throws {
        let banner = try body(of: "func mirrorStatusView(", in: "Views/MediaViewer/FeedMediaViewer+Actions.swift")
        XCTAssertTrue(banner.contains("mirrorStatus = nil"))
        XCTAssertFalse(banner.contains("deleteStatus = nil"))
    }

    /// From `start` to the next function in the file.
    private func body(of start: String, in path: String) throws -> String {
        let text = try source(path)
        let from = try XCTUnwrap(text.range(of: start), path)
        let rest = text[from.upperBound...]
        let end = rest.range(of: "\n    }\n")?.lowerBound ?? rest.endIndex
        return String(rest[..<end])
    }

    private func source(_ path: String) throws -> String {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HavenApp")
        return try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
    }
}
