import XCTest
@testable import MediaLogic

/// gruuv fit items 1 and 6 (RESEARCH NV_GRUUV_FIT_2026_12_05): a bulk
/// uploader no longer crowds everyone else out of one 500-event ask, and
/// follows with no songs on their own relays get one fallback ask.
final class NostrMusicPagingTests: XCTestCase {
    /// A relay holding `count` events, newest first, answering `limit` per ask (until inclusive).
    private func relay(_ count: Int, limit: Int) -> (Int?) async -> [(id: String, createdAt: Int, event: Int)] {
        { until in
            Array((0..<count).map { 10_000 - $0 }.filter { until == nil || $0 <= until! }.prefix(limit))
                .map { (id: "e\($0)", createdAt: $0, event: $0) }
        }
    }

    func testPagesPastTheLimitWithUntil() async {
        var asks: [Int?] = []
        let fetch = relay(1_200, limit: 500)
        let got = await NostrMusicRelayPlan.paged(limit: 500) { until in asks.append(until); return await fetch(until) }
        XCTAssertEqual(Set(got).count, 1_200, "every song, not just the newest 500")
        XCTAssertEqual(asks.count, 3)
        XCTAssertNil(asks[0])
    }

    func testStopsOnAShortPageAndAtMaxPages() async {
        var asks = 0
        let small = relay(40, limit: 500)
        _ = await NostrMusicRelayPlan.paged(limit: 500) { asks += 1; return await small($0) }
        XCTAssertEqual(asks, 1)
        asks = 0
        let huge = relay(100_000, limit: 500)
        let got = await NostrMusicRelayPlan.paged(limit: 500, maxPages: 8) { asks += 1; return await huge($0) }
        XCTAssertEqual(asks, 8)
        XCTAssertEqual(Set(got).count, 8 * 500 - 7, "pages overlap by the inclusive until second")
    }

    func testStopsWhenAFullPageBringsNothingNew() async {
        var asks = 0
        // 600 events all in one second: until can't move past them.
        let same: (Int?) async -> [(id: String, createdAt: Int, event: Int)] = { _ in
            (0..<500).map { (id: "e\($0)", createdAt: 5, event: $0) }
        }
        let got = await NostrMusicRelayPlan.paged(limit: 500) { asks += 1; return await same($0) }
        XCTAssertEqual(asks, 2)
        XCTAssertEqual(got.count, 500)
    }

    func testFallbackOnlyForFollowsWithNoSongs() {
        XCTAssertEqual(NostrMusicRelayPlan.fallbackAuthors(["bb", "aa", "cc", "aa"], found: ["CC"]), ["aa", "bb"])
        XCTAssertEqual(NostrMusicRelayPlan.fallbackRelay, "wss://drops.basspistol.org")
    }
}
