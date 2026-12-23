import XCTest
@testable import MediaLogic

/// Leaving during a load saves the time that load began at (0 for the full
/// window), so the next launch asks for all of it again. FeedService is not in this package,
/// so its wiring is checked in the source.
final class FeedLoadResumeTests: XCTestCase {
    func testAnUnfinishedLoadIsSavedFromWhereItBegan() {
        for mode in FeedMode.allCases {
            XCTAssertEqual(AccountFeedSnapshot.liveTimestamp(of: mode, lastEvent: 1_790_000_000, unfinishedSince: 0), 0, mode.rawValue)
        }
    }

    func testAnUnfinishedTopUpIsSavedFromWhereItBegan() {
        XCTAssertEqual(AccountFeedSnapshot.liveTimestamp(of: .following, lastEvent: 1_790_000_000, unfinishedSince: 1_789_000_000), 1_789_000_000)
        XCTAssertEqual(AccountFeedSnapshot.liveTimestamp(of: .popular, lastEvent: 1_790_000_000, unfinishedSince: 1_789_000_000), 0)
    }

    func testAFinishedLoadKeepsItsTime() {
        XCTAssertEqual(AccountFeedSnapshot.liveTimestamp(of: .following, lastEvent: 1_790_000_000, unfinishedSince: nil), 1_790_000_000)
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
        XCTAssertTrue(snaps.contains("lastEvent: lastEventTimestamp, unfinishedSince: unfinishedSince)"))
        XCTAssertTrue(snaps.contains("if refreshQueuedForMode != nil { return 0 }"))
        XCTAssertTrue(snaps.contains("guard feedLoadingTimeout?.isValid == true else { return nil }"))
        XCTAssertTrue(snaps.contains("return min(subscriptionRoundSince, lastEventTimestamp)"))
    }

    /// A tab keeps its own time, also when paused or not asked for yet, and
    /// also on disk (Discover). It resumes from that or its newest post,
    /// whichever is lower.
    func testASavedTabKeepsItsOwnTime() throws {
        let tabs = "Services/Feed/FeedService+ModeCache.swift"
        XCTAssertTrue(try function("captureModeCache", in: tabs).contains("resumeFrom: unfinishedSince ?? lastEventTimestamp\n"))
        XCTAssertTrue(try function("restoreModeCache", in: tabs).contains("lastEventTimestamp = min(newest, cache.resumeFrom ?? newest)"))
        XCTAssertTrue(try function("saveDiskModeCache", in: tabs).contains("resumeFrom: cache.resumeFrom)"))
        XCTAssertTrue(try function("loadDiskModeCache", in: tabs).contains("resumeFrom: disk.resumeFrom)"))
        XCTAssertTrue(try source(tabs).contains("var resumeFrom: Int64?\n"), "older files have none")
    }

    /// The load is over once its last posts are merged, not at the last answer.
    func testTheLoadEndsAfterItsLastPostsAreMerged() throws {
        let finish = try function("finishFeedLoad", in: "Services/Feed/FeedService+NoteBatching.swift")
        let merged = try XCTUnwrap(finish.range(of: "flushNoteBuffer(asLoad: true)"))
        XCTAssertNotNil(finish.range(of: "== load, self.pageLoadTimeout?.isValid != true { self.feedLoadingTimeout?.invalidate() }", range: merged.upperBound..<finish.endIndex))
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
    func testPausingMidLoadGoesBackToWhereItBegan() throws {
        let pause = try function("pauseFeed", in: "Services/Feed/FeedService+Lifecycle.swift")
        let reset = try XCTUnwrap(pause.range(of: "if let since = unfinishedSince { lastEventTimestamp = since }"))
        let dropped = try XCTUnwrap(pause.range(of: "feedLoadingTimeout?.invalidate()"))
        XCTAssertLessThan(reset.lowerBound, dropped.lowerBound)
    }

    /// A load begun while paused has the real timer, the one that takes the
    /// loading flag down. Swapped for the marker, the flag stayed up.
    func testReturningKeepsARunningLoadsTimer() throws {
        let resume = try function("resumeFeed", in: "Services/Feed/FeedService+Lifecycle.swift")
        XCTAssertTrue(resume.contains("if feedLoadingTimeout?.isValid != true {"))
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
