import XCTest
@testable import MediaLogic

/// Leaving during a full load saves 0 as the last-post time, so the next
/// launch asks for the whole window again. FeedService is not in this package,
/// so its wiring is checked in the source.
final class FeedLoadResumeTests: XCTestCase {
    func testAnUnfinishedLoadIsSavedAsZeroInEveryFeed() {
        for mode in FeedMode.allCases {
            XCTAssertEqual(AccountFeedSnapshot.liveTimestamp(of: mode, lastEvent: 1_790_000_000, unfinished: true), 0, mode.rawValue)
        }
    }

    func testAFinishedLoadKeepsItsTime() {
        XCTAssertEqual(AccountFeedSnapshot.liveTimestamp(of: .following, lastEvent: 1_790_000_000, unfinished: false), 1_790_000_000)
    }

    private func source(_ path: String) throws -> String {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../HavenApp").standardized
        return try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
    }

    private func function(_ name: String, in path: String) throws -> Substring {
        let text = try source(path)
        let start = try XCTUnwrap(text.range(of: "func \(name)("), "missing \(name)")
        let end = try XCTUnwrap(text.range(of: "\n    }\n", range: start.upperBound..<text.endIndex))
        return text[start.lowerBound..<end.lowerBound]
    }

    func testSnapshotsAskWhetherTheLoadHasFinished() throws {
        let snaps = try source("Services/Feed/FeedService+Snapshots.swift")
        XCTAssertTrue(snaps.contains("unfinished: isFullLoadRunning || refreshQueuedForMode != nil)"))
        XCTAssertTrue(snaps.contains("subscriptionRoundSince == 0 && feedLoadingTimeout?.isValid == true"))
    }

    /// The load is over once its last posts are merged, not at the last answer.
    func testTheLoadEndsAfterItsLastPostsAreMerged() throws {
        let finish = try function("finishFeedLoad", in: "Services/Feed/FeedService+NoteBatching.swift")
        let merged = try XCTUnwrap(finish.range(of: "flushNoteBuffer(asLoad: true)"))
        XCTAssertNotNil(finish.range(of: "== load { self.feedLoadingTimeout?.invalidate() }", range: merged.upperBound..<finish.endIndex))
        let ends = try source("Services/Feed/FeedService+NoteBatching.swift").components(separatedBy: "feedLoadingTimeout?.invalidate()")
        XCTAssertEqual(ends.count, 2, "nothing else in the file may end it sooner")
    }

    /// A full load of a restored feed may return only posts already here. The
    /// time must still leave 0, or every launch asks for the full window.
    func testPostsAlreadyHereMoveTheTime() throws {
        let apply = try function("applySnapshot", in: "Services/Feed/FeedService+NoteBatching.swift")
        let moved = try XCTUnwrap(apply.range(of: "if ts > lastEventTimestamp, !isPaused {"))
        let skipped = try XCTUnwrap(apply.range(of: "guard !seenIds.contains(note.id)"))
        XCTAssertLessThan(moved.lowerBound, skipped.lowerBound)
    }

    /// Read before the timer is dropped, or the load never looks unfinished.
    func testPausingMidLoadGoesBackToZero() throws {
        let pause = try function("pauseFeed", in: "Services/Feed/FeedService+Lifecycle.swift")
        let reset = try XCTUnwrap(pause.range(of: "if isFullLoadRunning || refreshQueuedForMode != nil { lastEventTimestamp = 0 }"))
        let dropped = try XCTUnwrap(pause.range(of: "feedLoadingTimeout?.invalidate()"))
        XCTAssertLessThan(reset.lowerBound, dropped.lowerBound)
    }

    /// A load begun while paused has the real timer, the one that takes the
    /// loading flag down. Swapped for the marker, the flag stayed up.
    func testReturningKeepsARunningLoadsTimer() throws {
        let resume = try function("resumeFeed", in: "Services/Feed/FeedService+Lifecycle.swift")
        XCTAssertTrue(resume.contains("if subscriptionRoundSince == 0, feedLoadingTimeout?.isValid != true {"))
        XCTAssertFalse(resume.contains("invalidate()"))
    }

    /// A late batch can move the time while refresh() waits for contacts.
    func testRefreshAsksFromZeroWhateverArrivedMeanwhile() throws {
        let lines = try function("refresh", in: "Services/Feed/FeedService+Lifecycle.swift")
            .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let asks = lines.indices.filter { lines[$0].hasSuffix("subscribeToAllRelays()") }
        XCTAssertEqual(asks.count, 3)
        for i in asks { XCTAssertTrue(lines[i - 1].hasSuffix("lastEventTimestamp = 0"), lines[i - 1]) }
    }

    /// refresh() does nothing while contacts load, which left the old feed's
    /// posts under the new feed's name.
    func testFollowingAndGlobalSwitchesWaitForContacts() throws {
        let switches = [
            ("Views/Feed/FeedView+TrustScope.swift", "mediaFeedMode = .global"),
            ("Views/Feed/FeedView+TrustScope.swift", "articlesFeedMode = mode"),
            ("Views/PollsFeedViews.swift", "pollsFeedMode = mode"),
            ("Views/Feed/FeedView+MacHeader.swift", "mediaFeedMode = .following"),
            ("Views/Feed/FeedView+ToolbarMenu.swift", "mediaFeedMode = .following"),
            ("Views/Feed/FeedView+Toolbar.swift", "mediaFeedMode = .following"),
        ]
        for (path, change) in switches {
            let text = try source(path)
            let set = try XCTUnwrap(text.range(of: change + "\n"), path)
            let next = text[set.upperBound...].prefix { $0 != "\n" }.trimmingCharacters(in: .whitespaces)
            XCTAssertEqual(next, "feedService.refreshAfterContactLoad()", "\(path): \(change)")
        }
    }
}
