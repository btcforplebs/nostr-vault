import XCTest
@testable import MediaLogic

/// Posts waiting behind the "New Posts" pill when you switch accounts are
/// saved with the feed, and nothing left out of a snapshot counts as seen.
final class FeedSnapshotWaitingPostsTests: XCTestCase {
    private func note(_ id: String, at seconds: Int) -> FeedNote {
        FeedNote(id: id, pubkey: "author", content: "hello \(id)",
                 createdAt: Date(timeIntervalSince1970: TimeInterval(1_790_000_000 + seconds)), tags: [], kind: 1)
    }

    /// A feed of `count` notes, newest first: n0 is the newest.
    private func feed(_ count: Int) -> [FeedNote] {
        (0..<count).map { note("n\($0)", at: -$0) }
    }

    func testWaitingPostsAreSavedNewestFirst() {
        let saved = AccountFeedSnapshot.notesToSave(
            [note("b", at: 2), note("a", at: 1)], waiting: [note("c", at: 3), note("d", at: 4)])
        XCTAssertEqual(saved.map(\.id), ["d", "c", "b", "a"])
    }

    func testPostBothShownAndWaitingIsSavedOnce() {
        let saved = AccountFeedSnapshot.notesToSave([note("a", at: 1)], waiting: [note("a", at: 1), note("b", at: 2)])
        XCTAssertEqual(saved.map(\.id), ["b", "a"])
    }

    func testFullPillPushesOutNothingShown() {
        let shown = feed(200)
        let waiting = (1...200).map { note("w\($0)", at: $0) }
        let saved = AccountFeedSnapshot.notesToSave(shown, waiting: waiting)
        XCTAssertEqual(Set(saved.map(\.id)), Set((shown + waiting).map(\.id)))
    }

    func testBurstStaysBounded() {
        let waiting = (1...3_000).map { note("w\($0)", at: $0) }
        let saved = AccountFeedSnapshot.notesToSave(feed(500), waiting: waiting)
        XCTAssertEqual(saved.count, AccountFeedSnapshot.maxNotes)
        XCTAssertEqual(saved.first?.id, "w3000")
    }

    /// Popular is ranked, not by date.
    func testFeedWithNothingWaitingKeepsItsOrder() {
        let ranked = [note("top", at: 1), note("second", at: 9), note("third", at: 5)]
        XCTAssertEqual(AccountFeedSnapshot.notesToSave(ranked, waiting: []).map(\.id), ["top", "second", "third"])
        XCTAssertEqual(AccountFeedSnapshot.notesToSave(feed(500), waiting: []).count, 200)
    }

    func testSeenAndResumeTimeComeFromWhatWasSaved() {
        let all = feed(500)
        let snap = AccountFeedSnapshot(notes: AccountFeedSnapshot.notesToSave(all, waiting: [note("w", at: 7)]),
                                       liveEventTimestamp: 1_790_000_050, feed: "Following")
        XCTAssertEqual(snap.seenIds, Set(snap.notes.map(\.id)))
        XCTAssertTrue(snap.seenIds.contains("w"))
        XCTAssertFalse(snap.seenIds.contains("n499"), "a post not saved must be able to come back")
        XCTAssertEqual(AccountFeedSnapshot.resumeTimestamp(snap.notes, live: snap.liveEventTimestamp), 1_790_000_007)
        XCTAssertEqual(AccountFeedSnapshot.resumeTimestamp([], live: 9), 0)
    }

    /// Popular's notes are computed, not asked from relays, so its last-post
    /// time is 0. Restored into Following, that must still mean "ask for all".
    func testResumeTimeOfZeroStaysZero() {
        XCTAssertEqual(AccountFeedSnapshot.resumeTimestamp(feed(3), live: 0), 0)
    }

    /// Opened from its own saved copy, a computed feed has a last-post time.
    /// Relays were never asked for it, so it is saved as 0.
    func testComputedFeedsAreSavedWithNoLastPostTime() {
        for mode in [FeedMode.popular, .catchUp, .underrated] {
            let live = AccountFeedSnapshot.liveTimestamp(of: mode, lastEvent: 1_790_000_000, unfinishedSince: nil)
            XCTAssertEqual(live, 0, mode.rawValue)
            XCTAssertEqual(AccountFeedSnapshot.resumeTimestamp(feed(3), live: live), 0, mode.rawValue)
        }
    }

    func testFeedsFromRelaysKeepTheirLastPostTime() {
        for mode in FeedMode.allCases where LocalDvmFeed(rawValue: mode.rawValue) == nil {
            XCTAssertEqual(AccountFeedSnapshot.liveTimestamp(of: mode, lastEvent: 1_790_000_000, unfinishedSince: nil), 1_790_000_000, mode.rawValue)
        }
    }

    func testResumeTimeIsTheLowerOfLiveAndNewestSaved() {
        let notes = feed(3)
        XCTAssertEqual(AccountFeedSnapshot.resumeTimestamp(notes, live: 1_790_000_100), 1_790_000_000)
        XCTAssertEqual(AccountFeedSnapshot.resumeTimestamp(notes, live: 1_789_999_000), 1_789_999_000)
    }

    /// A post dated below the newest 200 can still be waiting to be merged.
    func testOldWaitingPostLeavesNoGap() {
        let all = feed(500)
        let saved = AccountFeedSnapshot.notesToSave(all.filter { $0.id != "n300" }, waiting: [all[300]])
        XCTAssertEqual(saved.map(\.id), all.prefix(400).map(\.id))
    }

    /// Every feed there is, as snapshots name them.
    private var everyFeed: [String] {
        FeedMode.allCases.flatMap { mode in
            MediaFeedMode.allCases.map { AccountFeedSnapshot.feedId(mode, media: $0, articles: $0, polls: $0) }
        }.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    func testMediaArticlesAndPollsAreTwoFeedsEach() {
        XCTAssertEqual(everyFeed.count, FeedMode.allCases.count + 3)
        XCTAssertEqual(AccountFeedSnapshot.feedId(.media, media: .global, articles: .following, polls: .following), "Media|Global")
        XCTAssertEqual(AccountFeedSnapshot.feedId(.articles, media: .following, articles: .global, polls: .following), "Articles|Global")
        XCTAssertEqual(AccountFeedSnapshot.feedId(.polls, media: .following, articles: .following, polls: .global), "Polls|Global")
    }

    /// Left on Global, relaunched into Following: Global's time must not carry over.
    func testOnlyTheSameFeedResumesFromTheSavedTime() {
        let notes = feed(3)
        for saved in everyFeed {
            for opening in everyFeed {
                XCTAssertEqual(AccountFeedSnapshot.resumeTimestamp(notes, live: 1_790_000_000, savedFrom: saved, opening: opening),
                               saved == opening ? 1_790_000_000 : 0, "\(saved) into \(opening)")
            }
        }
        XCTAssertEqual(AccountFeedSnapshot.resumeTimestamp(notes, live: 0, savedFrom: "Following", opening: "Following"), 0)
    }

    func testAnUnknownFeedAsksForTheFullWindow() {
        XCTAssertEqual(AccountFeedSnapshot.resumeTimestamp(feed(3), live: 1_790_000_000, savedFrom: nil, opening: "Following"), 0)
    }

    /// The file an earlier build wrote: same fields, and a last-event time past
    /// its newest note because the waiting posts were left out.
    func testFileFromAnEarlierBuildLoadsAndAsksForTheFullWindow() throws {
        let json = """
        {"notes":[{"id":"a","pubkey":"p","content":"hi","createdAt":811692800,"tags":[],"kind":1,"isReply":false,
        "mediaURLs":[],"quotedEventIds":[]}],"followedPubkeys":["p"],"extendedNetworkPubkeys":[],"noteStats":{},
        "contactListContent":"","contactListPTags":[["p","p"]],"lastFetchedContactCount":1,
        "capturedAt":811692900,"lastEventTimestamp":1790000090}
        """
        let disk = try JSONDecoder().decode(DiskFeedSnapshot.self, from: Data(json.utf8))
        XCTAssertEqual(disk.notes.map(\.id), ["a"])
        XCTAssertNil(disk.ownContactListCreatedAt)
        XCTAssertNil(disk.feed)
        XCTAssertEqual(AccountFeedSnapshot.resumeTimestamp(disk.notes, live: disk.lastEventTimestamp,
                                                           savedFrom: disk.feed, opening: "Following"), 0)
    }

    /// An earlier build must be able to read a new file: it needs this field.
    func testNewFileStillCarriesTheLastEventTime() throws {
        let disk = DiskFeedSnapshot(notes: [], followedPubkeys: [], extendedNetworkPubkeys: [], noteStats: [:],
                                    contactListContent: "", contactListPTags: [], lastFetchedContactCount: 0,
                                    capturedAt: Date(), lastEventTimestamp: 5, ownContactListCreatedAt: nil, feed: "Media|Global")
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(disk)) as? [String: Any]
        XCTAssertEqual(object?["lastEventTimestamp"] as? Int, 5)
        XCTAssertEqual(object?["feed"] as? String, "Media|Global")
    }

    /// Source check: FeedService is not in this package.
    func testBothSnapshotsSaveWaitingPosts() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../HavenApp/Services/Feed/FeedService+Snapshots.swift").standardized
        let snaps = try String(contentsOf: root, encoding: .utf8)
        func function(_ name: String) throws -> Substring {
            let start = try XCTUnwrap(snaps.range(of: "func \(name)("), "missing \(name)")
            let end = try XCTUnwrap(snaps.range(of: "\n    }\n", range: start.upperBound..<snaps.endIndex))
            return snaps[start.lowerBound..<end.lowerBound]
        }
        XCTAssertTrue(try function("notesForSnapshot").contains("notesToSave(notes, waiting: pendingNotes + noteBuffer)"))
        XCTAssertTrue(try function("captureSnapshot").contains("notes: notesForSnapshot(),"))
        XCTAssertTrue(try function("captureSnapshot").contains("liveEventTimestamp: liveTimestampForSnapshot,"))
        XCTAssertTrue(try function("captureSnapshot").contains("feed: feedForSnapshot"))
        XCTAssertTrue(try function("saveDiskSnapshot").contains("let saved = notesForSnapshot()"))
        XCTAssertTrue(try function("saveDiskSnapshot").contains("resumeTimestamp(saved, live: liveTimestampForSnapshot)"))
        XCTAssertTrue(try function("saveDiskSnapshot").contains("feed: feedForSnapshot"))
        XCTAssertTrue(try function("restoreSnapshot").contains("savedFrom: snap.feed, opening: feedForSnapshot)"))
        XCTAssertTrue(try function("applyDiskSnapshot").contains("live: diskSnap.lastEventTimestamp, savedFrom: diskSnap.feed, opening: feedForSnapshot)"))
    }
}
