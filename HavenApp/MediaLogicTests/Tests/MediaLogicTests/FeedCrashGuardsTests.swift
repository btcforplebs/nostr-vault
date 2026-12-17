import XCTest
@testable import MediaLogic

/// RESEARCH NV_CRASH_AUDIT_FEED / NV_CRASH_FEEDTAB_SOURCES 2026-12-16.
final class FeedCrashGuardsTests: XCTestCase {

    // MARK: drain

    func testTakeLeavesEmptyBufferWithNoReservedStorage() {
        var buffer = Array(0..<50_000)
        let taken = BufferTake.take(&buffer)
        XCTAssertEqual(taken.count, 50_000)
        XCTAssertTrue(buffer.isEmpty)
        // The old removeAll(keepingCapacity: true) left a burst-sized buffer
        // allocated behind every flush; take leaves the empty singleton.
        XCTAssertEqual(buffer.capacity, 0)
    }

    func testTakeAgainAfterRefillReturnsOnlyNewItems() {
        var buffer = [1, 2, 3]
        _ = BufferTake.take(&buffer)
        buffer.append(4)
        XCTAssertEqual(BufferTake.take(&buffer), [4])
    }

    // MARK: dedupe

    private struct Row { let id: String }

    func testFreshSkipsIdsAlreadyShownOrQueued() {
        let batch = [Row(id: "a"), Row(id: "b"), Row(id: "c")]
        let fresh = FeedIdDedupe.fresh(batch, id: \.id, excluding: ["b"])
        XCTAssertEqual(fresh.map(\.id), ["a", "c"])
    }

    func testFreshDropsRepeatsInsideTheBatch() {
        let batch = [Row(id: "a"), Row(id: "a"), Row(id: "b")]
        XCTAssertEqual(FeedIdDedupe.fresh(batch, id: \.id, excluding: []).map(\.id), ["a", "b"])
    }

    // MARK: created_at

    func testSaneRange() {
        let now: Int64 = 1_800_000_000
        XCTAssertTrue(FeedEventTime.isSane(0, now: now))
        XCTAssertTrue(FeedEventTime.isSane(now + 600, now: now))
        XCTAssertFalse(FeedEventTime.isSane(now + 601, now: now))
        XCTAssertFalse(FeedEventTime.isSane(-1, now: now))
        XCTAssertFalse(FeedEventTime.isSane(.min, now: now))
        XCTAssertFalse(FeedEventTime.isSane(.max, now: now))
    }

    func testSecondsNeverTraps() {
        let now: Int64 = 1_800_000_000
        let huge = Date(timeIntervalSince1970: TimeInterval(Int64.max))
        XCTAssertEqual(FeedEventTime.seconds(huge, now: now), now + 600)
        XCTAssertEqual(FeedEventTime.seconds(Date(timeIntervalSince1970: TimeInterval(Int64.min)), now: now), 0)
        XCTAssertEqual(FeedEventTime.seconds(Date(timeIntervalSince1970: 1234.9), now: now), 1234)
    }

    func testCursorStepsBackSaturating() {
        XCTAssertEqual(FeedEventTime.before(100), 99)
        XCTAssertEqual(FeedEventTime.before(0), 0)
        XCTAssertEqual(FeedEventTime.before(.min), 0)
    }

    func testLiveOnAirWithExtremeCreatedAtDoesNotTrap() {
        let now: Int64 = 1_800_000_000
        XCTAssertFalse(LiveChat.isOnAir(status: "live", createdAt: .min, ends: nil, now: now))
        XCTAssertFalse(LiveChat.isOnAir(status: "live", createdAt: .max, ends: nil, now: now))
        XCTAssertTrue(LiveChat.isOnAir(status: "live", createdAt: now - 60, ends: nil, now: now))
        XCTAssertFalse(LiveChat.isOnAir(status: "live", createdAt: now - 3601, ends: nil, now: now))
    }

    // MARK: Parent fetches (note detail, reply drafts)

    func testParentEventDatedOutOfRangeIsRejected() {
        func event(_ createdAt: Int64) -> NostrEvent {
            NostrEvent(id: "a", pubkey: "b", created_at: createdAt, kind: 1, tags: [], content: "", sig: "")
        }
        // The check NoteDetailView+Parents and DraftParentLoader run before
        // a fetched parent goes into parentNotesCache.
        XCTAssertTrue(FeedEventTime.isSane(event(1_700_000_000).created_at))
        for bad: Int64 in [.max, .min, -1, FeedEventTime.nowSeconds() + 3600] {
            XCTAssertFalse(FeedEventTime.isSane(event(bad).created_at), "\(bad)")
        }
    }

    // MARK: By person (Following "By person" rows and last-seen)

    private func note(_ id: String, _ author: String, _ at: TimeInterval) -> FeedNote {
        FeedNote(id: id, pubkey: author, content: "hi", createdAt: Date(timeIntervalSince1970: at),
                 tags: [], kind: 1, repostedBy: nil)
    }

    func testByPersonRowsWithExtremeDatesDoNotTrap() {
        let notes = [note("1", "alice", TimeInterval(Int64.max)),
                     note("2", "alice", -.greatestFiniteMagnitude),
                     note("3", "bob", .infinity),
                     note("4", "bob", .nan),
                     note("5", "bob", 100)]
        let rows = ByPersonFeed.rows(notes: notes, follows: ["alice", "bob"], me: "me",
                                     lastSeen: ["alice": 50, "bob": 50])
        XCTAssertEqual(Set(rows.map(\.pubkey)), ["alice", "bob"])
    }

    func testMarkedSeenClampsAnExtremeDate() {
        let notes = [note("1", "alice", TimeInterval(Int64.max)), note("2", "alice", 100)]
        let seen = ByPersonFeed.markedSeen("alice", notes: notes, lastSeen: [:])
        // Clamped to the sane ceiling, not trapped or stored as Int64.max.
        let ceiling = FeedEventTime.nowSeconds() + FeedEventTime.futureSlack
        XCTAssertLessThanOrEqual(abs((seen["alice"] ?? 0) - ceiling), 5)
        let past = ByPersonFeed.markedSeen("alice", notes: [note("3", "alice", -1e300)], lastSeen: [:])
        XCTAssertEqual(past["alice"], 0)
    }

    // MARK: Repost inner created_at

    private func repost(innerCreatedAt: String) -> FeedNote {
        let inner = #"{"id":"\#(String(repeating: "a", count: 64))","pubkey":"\#(String(repeating: "b", count: 64))","#
            + #""created_at":\#(innerCreatedAt),"kind":1,"tags":[],"content":"hello","sig":"\#(String(repeating: "c", count: 128))"}"#
        return FeedNote(id: String(repeating: "d", count: 64), pubkey: String(repeating: "e", count: 64),
                        content: inner, createdAt: Date(timeIntervalSince1970: 1_700_000_000),
                        tags: [["e", String(repeating: "a", count: 64)]], kind: 6, verify: { _ in true })
    }

    func testRepostInnerDateIsKeptWhenSane() {
        let note = repost(innerCreatedAt: "1600000000")
        XCTAssertEqual(note.content, "hello")
        XCTAssertEqual(note.originalCreatedAt, Date(timeIntervalSince1970: 1_600_000_000))
    }

    func testRepostInnerDateOutOfRangeIsDropped() {
        for bad in ["9223372036854775807", "-9223372036854775808", "-1", "1e300"] {
            let note = repost(innerCreatedAt: bad)
            XCTAssertEqual(note.content, "hello", bad)
            // Before: kept as-is, and Broadcast's Int(...) trapped on it.
            XCTAssertNil(note.originalCreatedAt, bad)
            let shown = note.originalCreatedAt ?? note.createdAt
            XCTAssertEqual(Int(FeedEventTime.seconds(shown)), 1_700_000_000, bad)
        }
    }

    func testSavedOutOfRangeRepostDateIsDroppedOnDecode() throws {
        let saved = try JSONEncoder().encode(repost(innerCreatedAt: "1600000000"))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        // Date's default Codable is seconds since 2001.
        json["originalCreatedAt"] = Double(Int64.max)
        let tampered = try JSONSerialization.data(withJSONObject: json)
        let note = try JSONDecoder().decode(FeedNote.self, from: tampered)
        XCTAssertNil(note.originalCreatedAt)
    }
}
