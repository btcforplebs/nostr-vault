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
}
