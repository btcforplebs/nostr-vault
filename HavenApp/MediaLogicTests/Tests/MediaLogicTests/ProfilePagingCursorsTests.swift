import XCTest
@testable import MediaLogic

/// Profile paging skipped days (Logen 12-10: 100 of 556 posts shown). Each
/// relay now pages from its own oldest post and posts below the slowest
/// relay's cursor wait. The simulations run on Logen's real posts, as each
/// of his relays held them on 2026-12-11 (`Fixtures/ProfilePaging`).
final class ProfilePagingCursorsTests: XCTestCase {
    private typealias Post = (id: String, at: Int64)
    private let limit = 50

    private func relayStores() throws -> [String: [Post]] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "logen_relays_2026_12_11", withExtension: "json",
                                                  subdirectory: "Fixtures/ProfilePaging"))
        let doc = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let relays = try XCTUnwrap(doc["relays"] as? [String: [[Any]]])
        return relays.mapValues { rows in
            rows.map { (id: $0[0] as! String, at: Int64($0[1] as! Int)) }
                .sorted { $0.at != $1.at ? $0.at > $1.at : $0.id > $1.id }
        }
    }

    /// What a relay answers `{"until": until, "limit": limit}` with.
    private func answer(_ store: [Post], until: Int64?) -> [Post] {
        Array(store.filter { until == nil || $0.at <= until! }.prefix(limit))
    }

    private func union(_ stores: [String: [Post]]) -> [String: Int64] {
        var all: [String: Int64] = [:]
        for posts in stores.values { for p in posts { all[p.id] = p.at } }
        return all
    }

    /// Everything on the relays at or above the oldest post shown is shown:
    /// no day is skipped.
    private func assertNoGap(shown: [String: Int64], all: [String: Int64], _ step: String,
                             file: StaticString = #filePath, line: UInt = #line) {
        guard let bottom = shown.values.min() else { return }
        let missing = all.filter { $0.value >= bottom && shown[$0.key] == nil }
        XCTAssertTrue(missing.isEmpty, "\(step): \(missing.count) posts skipped above \(bottom)", file: file, line: line)
    }

    /// Runs the new paging: opening load, then pages until no relay has more.
    /// Checks for a gap after every round. Returns the pages it took.
    @discardableResult
    private func runCursorPaging(_ stores: [String: [Post]], pages maxPages: Int = 200,
                                 slowOnce: Set<String> = []) -> (shown: [String: Int64], pages: Int) {
        let all = union(stores)
        var cursors = ProfilePagingCursors(limit: limit)
        var received: [String: Int64] = [:]
        var slow = slowOnce
        func round(_ asks: [(String, Int64?)]) {
            for (relay, _) in asks { cursors.beginRound(relay) }
            for (relay, until) in asks {
                // Misses the answer timeout this once: the page's timer ends
                // its round with nothing, and it stays `.unknown`.
                if slow.remove(relay) != nil { cursors.endRounds([relay]); continue }
                for post in answer(stores[relay] ?? [], until: until) {
                    received[post.id] = post.at
                    cursors.received(relay, at: post.at)
                }
                cursors.answered(relay, finished: true)
            }
        }
        func shown() -> [String: Int64] { received.filter { cursors.shows($0.value) } }

        round(stores.keys.map { ($0, nil) })
        // A relay slow on purpose has not answered yet: its posts are late, not skipped.
        if slowOnce.isEmpty { assertNoGap(shown: shown(), all: all, "opening") }
        var pages = 0
        while cursors.hasMore, pages < maxPages {
            pages += 1
            // As the loader asks: the newest post shown or waiting.
            let asks = cursors.nextPage(Array(stores.keys).sorted(), newestKnown: received.values.max())
            round(asks.map { ($0.key, Optional($0.until)) })
            assertNoGap(shown: shown(), all: all, "page \(pages)")
        }
        return (shown(), pages)
    }

    // MARK: - Logen's relays

    func testTheOldPagingSkipsDaysOnLogensRelays() throws {
        // The bug, kept as a record: one `until` from the oldest post on the
        // page, sent to every relay.
        let stores = try relayStores()
        let all = union(stores)
        var shown: [String: Int64] = [:]
        for store in stores.values { for p in answer(store, until: nil) { shown[p.id] = p.at } }
        let bottom = try XCTUnwrap(shown.values.min())
        let skipped = all.filter { $0.value >= bottom && shown[$0.key] == nil }.count
        XCTAssertGreaterThan(skipped, 300, "the opening load alone left a hole")
    }

    func testOpeningShowsOnlyWhatEveryFullRelayHasReached() throws {
        let stores = try relayStores()
        var cursors = ProfilePagingCursors(limit: limit)
        var received: [String: Int64] = [:]
        for relay in stores.keys { cursors.beginRound(relay) }
        for (relay, store) in stores {
            for p in answer(store, until: nil) { received[p.id] = p.at; cursors.received(relay, at: p.at) }
            cursors.answered(relay, finished: true)
        }
        // nos.social and damus reach back weeks in 50 posts; the btcforplebs
        // relays and primal only hours. The floor is the newest of those.
        let fullPageOldest = stores.compactMap { _, store -> Int64? in
            store.count > limit ? answer(store, until: nil).last?.at : nil
        }
        XCTAssertEqual(cursors.floor, fullPageOldest.max())
        XCTAssertGreaterThan(fullPageOldest.max()! - fullPageOldest.min()!, 7 * 86_400,
                             "the sparse relays do reach back over a week")
        // nos.lol holds none of his posts: nothing more there.
        XCTAssertEqual(cursors.relays["nos.lol"]?.state, .exhausted)
    }

    func testPagingLogensRelaysNeverSkipsAPost() throws {
        let stores = try relayStores()
        let (shown, pages) = runCursorPaging(stores)
        XCTAssertEqual(Set(shown.keys), Set(union(stores).keys), "every post reaches the page in the end")
        XCTAssertLessThan(pages, 40)
    }

    /// Tron 12-11: a relay still `.unknown` after the 8 s answer timeout was
    /// asked from the oldest post shown, so the days only it held, between
    /// that post and the top, never came (Dec 3 to Nov 5). Here a sparse
    /// relay reaches back weeks, a busy one hours, and the slow one holds
    /// the last two days nobody else has.
    func testARelayThatMissesTheTimeoutIsAskedFromTheNewestPost() {
        let now: Int64 = 1_796_000_000
        let stores: [String: [Post]] = [
            "sparse": (0..<60).map { (id: "s\($0)", at: now - Int64($0) * 86_400) },
            "busy": (0..<60).map { (id: "b\($0)", at: now - Int64($0) * 600) },
            "slow": (0..<20).map { (id: "o\($0)", at: now - 3_000 - Int64($0) * 7_200) },
        ]
        let (shown, _) = runCursorPaging(stores, slowOnce: ["slow"])
        XCTAssertEqual(Set(shown.keys), Set(union(stores).keys), "the slow relay's posts all come")
    }

    func testNextPageAsksAnUnheardRelayFromTheNewestPost() {
        var cursors = ProfilePagingCursors(limit: 2)
        cursors.beginRound("fast"); cursors.beginRound("slow"); cursors.beginRound("done")
        cursors.received("fast", at: 900); cursors.received("fast", at: 800)
        cursors.answered("fast", finished: true)
        cursors.answered("done", finished: true)
        cursors.endRounds(["slow"])   // missed the timeout
        let page = cursors.nextPage(["fast", "slow", "slow", "done"], newestKnown: 900)
        XCTAssertEqual(page.map(\.key), ["fast", "slow"])
        XCTAssertEqual(page.map(\.until), [800, 900], "slow is asked from the top, not from 800")
    }

    /// primal holds a 2025-04-29 post right after its November posts. Once
    /// primal is exhausted it sits on the page's bottom, but it must not
    /// show (or set the next page) while other relays still have November.
    func testAStray2025PostWaitsForTheOtherRelays() throws {
        let stores = try relayStores()
        let stray = try XCTUnwrap(stores["relay.primal.net"]?.first { $0.at < 1_767_225_600 })
        var cursors = ProfilePagingCursors(limit: limit)
        cursors.beginRound("primal"); cursors.beginRound("btcforplebs")
        // primal's last page: three November posts and the 2025 one.
        for at in [Int64(1_795_600_000), 1_795_550_000, 1_795_520_000, stray.at] { cursors.received("primal", at: at) }
        cursors.answered("primal", finished: true)
        for i in 0..<limit { cursors.received("btcforplebs", at: 1_795_700_000 - Int64(i) * 600) }
        cursors.answered("btcforplebs", finished: true)
        XCTAssertFalse(cursors.shows(stray.at))
        XCTAssertFalse(cursors.shows(1_795_600_000), "below btcforplebs' cursor, which may have more")
        XCTAssertEqual(cursors.until(for: "btcforplebs", fallback: stray.at), 1_795_700_000 - 49 * 600)
        XCTAssertNil(cursors.until(for: "primal", fallback: stray.at))
    }

    // MARK: - Rounds

    func testAQuietRelayGetsASecondChanceThenStops() {
        var cursors = ProfilePagingCursors(limit: limit)
        cursors.beginRound("slow")
        cursors.endRounds(["slow"])   // timed out with nothing
        XCTAssertEqual(cursors.relays["slow"]?.state, .unknown)
        XCTAssertNil(cursors.floor, "offline: the last visit's posts all stay")
        XCTAssertTrue(cursors.hasMore)
        XCTAssertEqual(cursors.until(for: "slow", fallback: 500), 500, "asked from the oldest post known")
        cursors.beginRound("slow")
        cursors.answered("slow", finished: false)
        XCTAssertEqual(cursors.relays["slow"]?.state, .exhausted)
        XCTAssertFalse(cursors.hasMore)
    }

    func testACutShortPageStillMovesTheCursor() {
        var cursors = ProfilePagingCursors(limit: limit)
        cursors.beginRound("r")
        for at in [Int64(900), 800, 700] { cursors.received("r", at: at) }
        cursors.answered("r", finished: false)
        XCTAssertEqual(cursors.relays["r"]?.state, .open(until: 700))
    }

    func testPostsOutsideARoundDoNotMoveTheCursor() {
        var cursors = ProfilePagingCursors(limit: 2)
        cursors.beginRound("r")
        cursors.received("r", at: 900); cursors.received("r", at: 800)
        cursors.answered("r", finished: true)
        // The opening subscription stays open; a new post arrives later.
        cursors.received("r", at: 1000)
        XCTAssertEqual(cursors.relays["r"]?.state, .open(until: 800))
    }

    /// A reopen: the last visit's posts are drawn at once, then held back
    /// if the relays' first pages have not reached them, so none sits above
    /// a gap, and they come back with the pages.
    func testSnapshotPostsBelowTheFloorWait() {
        var cursors = ProfilePagingCursors(limit: 2)
        let snapshot: [Post] = [(id: "s1", at: 300), (id: "s2", at: 100)]
        XCTAssertEqual(cursors.split(snapshot, createdAt: \.at).shown.map(\.id), ["s1", "s2"],
                       "before any relay answers, everything shows")
        cursors.beginRound("r")
        cursors.received("r", at: 400); cursors.received("r", at: 250)
        cursors.answered("r", finished: true)
        let split = cursors.split(snapshot, createdAt: \.at)
        XCTAssertEqual(split.shown.map(\.id), ["s1"])
        XCTAssertEqual(split.held.map(\.id), ["s2"])
        cursors.beginRound("r")
        cursors.received("r", at: 250)
        cursors.answered("r", finished: true)
        XCTAssertNil(cursors.floor)
        XCTAssertEqual(cursors.split(snapshot, createdAt: \.at).held.count, 0)
    }
}
