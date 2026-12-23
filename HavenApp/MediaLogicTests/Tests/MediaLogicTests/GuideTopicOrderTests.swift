import XCTest
@testable import MediaLogic

/// NV_FIRST_RUN_APPLE_2026_12_03 cause 4: after the first follow, that
/// person's whole backlog filled the topic feed and hid new faces.
final class GuideTopicOrderTests: XCTestCase {
    func testAppliesOnlyWhileTheGuideRunsBelowFive() {
        XCTAssertTrue(GuideTopicOrder.applies(phase: .hint, follows: 0))
        XCTAssertTrue(GuideTopicOrder.applies(phase: .browsing, follows: 4))
        XCTAssertFalse(GuideTopicOrder.applies(phase: .browsing, follows: 5))
        XCTAssertFalse(GuideTopicOrder.applies(phase: .off, follows: 2))
    }

    func testAtMostTwoPostsPerPersonInOrder() {
        let posts = [("a", 1), ("a", 2), ("b", 3), ("a", 4), ("A", 5), ("b", 6), ("b", 7)]
        let kept = GuideTopicOrder.capped(posts) { $0.0 }.map(\.1)
        XCTAssertEqual(kept, [1, 2, 3, 6])
    }

    func testItemsWithNoAuthorStay() {
        let kept = GuideTopicOrder.capped([1, 2, 3, 4], limit: 1) { $0 % 2 == 0 ? "x" : nil }
        XCTAssertEqual(kept, [1, 2, 3])
    }

    func testTheTopicFeedPutsStrangersFirstInTheGuide() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("HavenApp/Views/HashtagsFeedViews.swift")
        let src = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(src.contains("GuideTopicOrder.applies(phase: guide.phase, follows: guide.meter.count)"))
        XCTAssertTrue(src.contains("""
                        if guideOrder {
                            othersRows
                            followsRows
"""))
        XCTAssertTrue(src.contains("if !guideOrder { model.rowAppeared(note, in: .follows) }"))
        // Someone followed after the feed loaded leaves the strangers at once.
        XCTAssertTrue(src.contains("hold.shown.others.filter { !followed.contains($0.pubkey) }"))
    }
}
