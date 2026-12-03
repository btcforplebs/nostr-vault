import XCTest
@testable import MediaLogic

/// NV_FIRST_RUN_APPLE_2026_12_03 cause 7: Discover was blank for over 72 s
/// after the guide's last card.
final class FeedRetryRuleTests: XCTestCase {
    func testNeverBlank() {
        XCTAssertEqual(FeedRetryRule.screen(hasPosts: true, loading: true), .feed)
        XCTAssertEqual(FeedRetryRule.screen(hasPosts: true, loading: false), .feed)
        XCTAssertEqual(FeedRetryRule.screen(hasPosts: false, loading: true), .loading)
        XCTAssertEqual(FeedRetryRule.screen(hasPosts: false, loading: false), .retry)
    }

    func testCoversFollowingAndDiscoverOnly() {
        XCTAssertTrue(FeedRetryRule.covers(.following))
        XCTAssertTrue(FeedRetryRule.covers(.discovery))
        XCTAssertFalse(FeedRetryRule.covers(.hashtags))
        XCTAssertFalse(FeedRetryRule.covers(.popular))
        XCTAssertFalse(FeedRetryRule.covers(.reels))
    }

    func testRetriesBackOffThenStop() {
        XCTAssertEqual(FeedRetryRule.delay(attempt: 1), 4)
        XCTAssertEqual(FeedRetryRule.delay(attempt: 3), 16)
        XCTAssertEqual(FeedRetryRule.delay(attempt: 4), 30)
        XCTAssertTrue(FeedRetryRule.triesAgain(done: 0))
        XCTAssertTrue(FeedRetryRule.triesAgain(done: FeedRetryRule.autoTries - 1))
        XCTAssertFalse(FeedRetryRule.triesAgain(done: FeedRetryRule.autoTries))
    }

    func testTheFeedUsesTheRule() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("HavenApp/Views/Feed")
        let src = try String(contentsOf: root.appendingPathComponent("FeedView+RootContent.swift"), encoding: .utf8)
        XCTAssertTrue(src.contains("FeedRetryView(feedService: feedService)"))
        XCTAssertTrue(src.contains("} else if retryScreen == .loading {"))
        let view = try String(contentsOf: root.appendingPathComponent("FeedRetryView.swift"), encoding: .utf8)
        XCTAssertTrue(view.contains("Label(FeedRetryRule.tryAgain"))
    }
}
