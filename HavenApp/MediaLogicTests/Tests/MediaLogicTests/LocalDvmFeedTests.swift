import XCTest
@testable import MediaLogic

final class LocalDvmFeedTests: XCTestCase {
    private let a = String(repeating: "a", count: 64)
    private let b = String(repeating: "b", count: 64)

    func testFollowsJSONIsSortedLowercaseHexOnly() {
        let json = LocalDvmFeed.followsJSON([b, a.uppercased(), a, "npub1xyz", ""])
        XCTAssertEqual(json, "[\"\(a)\",\"\(b)\"]")
        XCTAssertEqual(LocalDvmFeed.followsJSON([]), "[]")
    }

    func testOnlyCatchUpSkipsTheTrustGraph() {
        XCTAssertFalse(LocalDvmFeed.catchUp.needsTrustGraph)
        XCTAssertTrue(LocalDvmFeed.popular.needsTrustGraph)
        XCTAssertTrue(LocalDvmFeed.underrated.needsTrustGraph)
    }

    /// FeedMode maps onto these by raw value: a rename on one side would
    /// silently drop the feed from the local DVM path.
    func testRawValuesMatchTheFeedPicker() {
        XCTAssertEqual(LocalDvmFeed.allCases.map(\.rawValue), ["Popular", "Catch Up", "Underrated"])
    }
    /// Logen 2026-11-11: Underrated ran out onto the background.
    func testEndOfListOnlyOnALoadedLocalDvmFeedWithNotes() {
        XCTAssertTrue(LocalDvmFeed.showsEndOfList(mode: .underrated, hasNotes: true, isLoading: false))
        XCTAssertFalse(LocalDvmFeed.showsEndOfList(mode: nil, hasNotes: true, isLoading: false), "Home, Articles, Global")
        XCTAssertFalse(LocalDvmFeed.showsEndOfList(mode: .popular, hasNotes: false, isLoading: false), "empty state owns it")
        XCTAssertFalse(LocalDvmFeed.showsEndOfList(mode: .catchUp, hasNotes: true, isLoading: true))
    }

    // Logen 2026-11-15: Underrated refreshes more and shows more.

    func testEndOfListWaitsWhileUnderratedHasMoreToShow() {
        XCTAssertFalse(LocalDvmFeed.showsEndOfList(mode: .underrated, hasNotes: true, isLoading: false, hasMore: true))
        XCTAssertTrue(LocalDvmFeed.showsEndOfList(mode: .underrated, hasNotes: true, isLoading: false, hasMore: false))
    }

    func testOnlyUnderratedRecomputesOnEveryOpenAndOnATimer() {
        XCTAssertTrue(LocalDvmFeed.underrated.recomputesOnEveryOpen)
        XCTAssertTrue(LocalDvmFeed.underrated.refreshesWhileOnScreen)
        XCTAssertFalse(LocalDvmFeed.popular.recomputesOnEveryOpen)
        XCTAssertFalse(LocalDvmFeed.catchUp.refreshesWhileOnScreen)
        XCTAssertEqual(LocalDvmFeed.quietRefreshInterval, 600)
    }

    func testUnderratedShowsFiftyAtATime() {
        let page = LocalDvmFeed.underrated.pageSize
        XCTAssertEqual(page, 50)
        XCTAssertNil(LocalDvmFeed.popular.pageSize, "Popular is shown whole")
        XCTAssertEqual(LocalDvmFeed.shownCount(total: 300, revealed: 0, pageSize: page), 50)
        XCTAssertEqual(LocalDvmFeed.shownCount(total: 30, revealed: 0, pageSize: page), 30)
        XCTAssertEqual(LocalDvmFeed.shownCount(total: 120, revealed: 150, pageSize: page), 120)
        XCTAssertEqual(LocalDvmFeed.shownCount(total: 100, revealed: 0, pageSize: nil), 100)
    }

    func testReachingTheEndAsksForFiftyMoreUntilAllAreShown() {
        let page = LocalDvmFeed.underrated.pageSize
        XCTAssertEqual(LocalDvmFeed.nextRevealed(total: 300, revealed: 50, pageSize: page), 100)
        XCTAssertEqual(LocalDvmFeed.nextRevealed(total: 300, revealed: 0, pageSize: page), 100)
        XCTAssertEqual(LocalDvmFeed.nextRevealed(total: 120, revealed: 100, pageSize: page), 150)
        XCTAssertNil(LocalDvmFeed.nextRevealed(total: 120, revealed: 150, pageSize: page), "all shown")
        XCTAssertNil(LocalDvmFeed.nextRevealed(total: 40, revealed: 0, pageSize: page), "one page holds it")
        XCTAssertNil(LocalDvmFeed.nextRevealed(total: 300, revealed: 50, pageSize: nil), "not paged")
    }

    func testEndOfListCopyIsPerFeed() {
        XCTAssertEqual(LocalDvmFeed.underrated.endOfListStatus + " Pull to refresh.",
                       "That's the underrated list from the last two days. Pull to refresh.")
        XCTAssertEqual(Set(LocalDvmFeed.allCases.map(\.endOfListStatus)).count, 3)
    }

    // MARK: Underrated's empty state (haven-go underratedEmptyReason)

    func testUnderratedReasonIsReadFromTheRelaysEmptyAnswer() {
        XCTAssertEqual(UnderratedEmptyReason.parse(#"{"reason":"web_incomplete"}"#), .webIncomplete)
        XCTAssertEqual(UnderratedEmptyReason.parse(#"{"reason":"nothing_qualified"}"#), .nothingQualified)
        XCTAssertEqual(UnderratedEmptyReason.parse(#"{"reason":"web_not_ready"}"#), .webNotReady)
        // A list of notes, an error, or a reason this build doesn't know: none.
        XCTAssertNil(UnderratedEmptyReason.parse(#"[{"id":"x"}]"#))
        XCTAssertNil(UnderratedEmptyReason.parse("[]"))
        XCTAssertNil(UnderratedEmptyReason.parse(#"{"error":"relay not running"}"#))
        XCTAssertNil(UnderratedEmptyReason.parse(#"{"reason":"something_new"}"#))
    }

    /// Logen 2026-11-11: a follows-only web offered Refresh, which cannot
    /// help. web_incomplete offers Build your wider network; everything else
    /// keeps Refresh Feed.
    func testUnderratedEmptyStatePicksTheButtonFromTheReason() {
        let incomplete = UnderratedEmptyState.of(reason: .webIncomplete, building: false)
        XCTAssertEqual(incomplete.title, "Underrated needs your wider web")
        XCTAssertEqual(incomplete.action, .buildWiderNetwork)
        XCTAssertFalse(incomplete.subtitle.contains("Check back later"))

        for reason in [UnderratedEmptyReason.nothingQualified, .webNotReady, nil] {
            let state = UnderratedEmptyState.of(reason: reason, building: false)
            XCTAssertEqual(state.action, .refreshFeed, "\(String(describing: reason))")
            XCTAssertEqual(state.title, "Nothing underrated yet")
        }

        // While the job runs the button says so and can't be tapped again.
        XCTAssertEqual(UnderratedEmptyState.of(reason: .webIncomplete, building: true).action, .buildingWiderNetwork)
        XCTAssertEqual(UnderratedEmptyState.of(reason: nil, building: true).action, .buildingWiderNetwork)
    }
}

/// Logen 2026-11-28 "hide them on both": spam and noise in the relay's
/// Popular / Catch Up / Underrated answer is dropped, as Android does.
final class LocalDvmFeedNoiseTests: XCTestCase {
    private func note(_ content: String, kind: Int = 1, tags: [[String]] = []) -> FeedNote {
        FeedNote(id: UUID().uuidString, pubkey: String(repeating: "c", count: 64), content: content,
                 createdAt: Date(), tags: tags, kind: kind, repostedBy: nil)
    }

    func testSpamAndNoiseRowsAreDropped() {
        XCTAssertFalse(LocalDvmFeed.shows(note("Join our WhatsApp group for free bitcoin")))
        XCTAssertFalse(LocalDvmFeed.shows(note("{\"method\":\"pay_invoice\"}")))
        XCTAssertFalse(LocalDvmFeed.shows(note(String(repeating: "🚀", count: 25))))
        XCTAssertFalse(LocalDvmFeed.shows(note("   ")))
        let stuffed = (0..<8).map { ["t", "tag\($0)"] }
        XCTAssertFalse(LocalDvmFeed.shows(note("#a #b", tags: stuffed)))
    }

    func testOrdinaryNotesBareRepostsAndArticlesStay() {
        XCTAssertTrue(LocalDvmFeed.shows(note("A quiet note worth a read")))
        XCTAssertTrue(LocalDvmFeed.shows(note("", kind: 6, tags: [["e", String(repeating: "d", count: 64)]])))
        XCTAssertTrue(LocalDvmFeed.shows(note(String(repeating: "\n", count: 25) + "-----", kind: 30023)))
    }
}
