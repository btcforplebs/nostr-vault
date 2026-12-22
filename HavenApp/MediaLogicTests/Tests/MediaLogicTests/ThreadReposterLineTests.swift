import XCTest

/// Issue #4007: the threaded feed showed a reposted note with only a small
/// repost mark, never who reposted it. Its line now draws the same tappable
/// "X reposted" line as the full post. The views aren't in this package, so
/// this pins the wiring in their source.
final class ThreadReposterLineTests: XCTestCase {
    private func source(_ name: String) throws -> String {
        let app = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(contentsOf: app.appendingPathComponent("HavenApp/Views/Components/\(name).swift"),
                          encoding: .utf8)
    }

    func testCondensedLineDrawsTheReposterAndOpensTheirProfile() throws {
        let line = try source("CondensedNoteLine")
        XCTAssertTrue(line.contains("RepostedByLine(name: reposterName) { onProfile?(reposter) }"))
        XCTAssertTrue(line.contains("parts.append(\"\\(reposterName) reposted\")"), "VoiceOver says it too")
    }

    func testThreadCardNamesTheReposterAsTheFullPostDoes() throws {
        let card = try source("FeedThreadCard")
        XCTAssertTrue(card.contains(
            "reposterName: note.repostedBy.map { profileFor($0)?.bestName ?? CondensedNoteLine.shortKey($0) }"))
    }

    /// Both skip a redraw when their inputs are equal: a reposter's profile
    /// landing late has to count, or the line stays on "npub…".
    func testALateReposterProfileRedrawsTheLine() throws {
        XCTAssertTrue(try source("CondensedNoteLine").contains("lhs.reposterName == rhs.reposterName"))
        XCTAssertTrue(try source("FeedThreadCardInput").contains(
            "if let reposter = note.repostedBy { profiles.append(profileFor(reposter)) }"))
    }
}
