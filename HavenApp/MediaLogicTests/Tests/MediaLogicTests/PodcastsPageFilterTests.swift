import XCTest
@testable import MediaLogic

/// The Podcasts page's Show / Sort / search rules. Android
/// `PodcastsPageFilterTest.kt` and web `podcasts-page-filter.test.js` pin
/// the same cases.
final class PodcastsPageFilterTests: XCTestCase {
    private func people(_ ring: PodcastDiscoveryRing, count: Int, latest: Int64) -> PodcastDiscoveryPeople {
        var p = PodcastDiscoveryPeople()
        for i in 0..<count { p.add(String(format: "%064x", i + 1), ring: ring, at: latest) }
        return p
    }

    private func show(_ key: String, _ ring: PodcastDiscoveryRing, count: Int = 1, latest: Int64 = 0,
                      title: String? = nil) -> DiscoveredNostrShow {
        var s = DiscoveredNostrShow(pubkey: key, title: title)
        s.people = people(ring, count: count, latest: latest)
        return s
    }

    private func feed(_ url: String, _ ring: PodcastDiscoveryRing, count: Int = 1, latest: Int64 = 0) -> DiscoveredPodcastFeed {
        DiscoveredPodcastFeed(url: url, people: people(ring, count: count, latest: latest))
    }

    func testShowFilterHidesOtherSections() {
        var f = PodcastsPageFilter()
        XCTAssertTrue(PodcastsPageSection.allCases.allSatisfy(f.isVisible))
        XCTAssertFalse(f.isFiltered)
        f.show = .mine
        XCTAssertEqual(PodcastsPageSection.allCases.filter(f.isVisible), [.myShows, .newEpisodes])
        f.show = .follows
        XCTAssertEqual(PodcastsPageSection.allCases.filter(f.isVisible), [.follows])
        f.show = .hop2
        XCTAssertEqual(PodcastsPageSection.allCases.filter(f.isVisible), [.hop2])
        XCTAssertTrue(f.isFiltered)
        XCTAssertTrue(PodcastsPageFilter(sort: .recentlyShared).isFiltered)
        XCTAssertFalse(PodcastsPageFilter(query: "x").isFiltered, "search alone doesn't fill the menu icon")
    }

    func testSearchMatchesEveryWordIgnoringCaseAndAccents() {
        XCTAssertTrue(PodcastsPageFilter.matches(query: "", [nil]))
        XCTAssertTrue(PodcastsPageFilter.matches(query: "  ", ["anything"]))
        XCTAssertTrue(PodcastsPageFilter.matches(query: "cafe bitcoin", ["Bitcoin Café", "Alice"]))
        XCTAssertTrue(PodcastsPageFilter.matches(query: "café alice", ["Bitcoin Cafe", nil, "alice"]))
        XCTAssertFalse(PodcastsPageFilter.matches(query: "cafe bob", ["Bitcoin Café", "Alice"]))
        XCTAssertFalse(PodcastsPageFilter.matches(query: "x", [nil, nil]))
    }

    func testMergedKeepsDiscoveryOrderAndSplitsByRing() {
        let rows = PodcastsPageFilter.merged(
            shows: [show("s-hop", .circle, count: 5, latest: 9), show("s-web", .web, count: 1, latest: 1)],
            feeds: [feed("https://f-web", .web, count: 3, latest: 2), feed("https://f-hop", .circle, count: 5, latest: 10)])
        XCTAssertEqual(rows.map(\.id), ["url:https://f-web", "p:s-web", "url:https://f-hop", "p:s-hop"],
                       "web before Hop 2, then more people, then newest")
        let split = PodcastsPageFilter.split(rows)
        XCTAssertEqual(split.follows.map(\.id), ["url:https://f-web", "p:s-web"])
        XCTAssertEqual(split.hop2.map(\.id), ["url:https://f-hop", "p:s-hop"])
    }

    func testSortOrders() {
        let rows = ["a", "b", "c", "d"]
        let shared: [String: Int64] = ["a": 1, "b": 5, "c": 5, "d": 3]
        let newest: [String: Date] = ["b": Date(timeIntervalSince1970: 10), "d": Date(timeIntervalSince1970: 20)]
        func sorted(_ order: PodcastsSortOrder) -> [String] {
            PodcastsPageFilter(sort: order).sorted(rows, latestShare: { shared[$0]! }, newest: { newest[$0] })
        }
        XCTAssertEqual(sorted(.mostShared), ["a", "b", "c", "d"])
        XCTAssertEqual(sorted(.recentlyShared), ["b", "c", "d", "a"], "ties keep Most-shared order")
        XCTAssertEqual(sorted(.newestEpisode), ["d", "b", "a", "c"], "unloaded rows keep Most-shared order after")
    }

    func testNewEpisodesNewestFirstEachOnce() throws {
        var s = DiscoveredNostrShow(pubkey: "k", title: "Show")
        s.episodes = [
            NostrPodcastEpisode(eventId: "1", kind: 54, pubkey: "k", title: "Old", audioURL: "https://a/1.mp3", published: 10),
            NostrPodcastEpisode(eventId: "2", kind: 54, pubkey: "k", title: "New", audioURL: "https://a/2.mp3", published: 30),
            NostrPodcastEpisode(eventId: "3", kind: 54, pubkey: "k", title: "Mid", audioURL: "https://a/3.mp3", published: 20),
        ]
        let refs = s.episodes.compactMap { PodcastEpisodeRef(nostr: $0, show: s) }
        let out = PodcastsPageFilter.newEpisodes(refs + [refs[0]])
        XCTAssertEqual(out.map(\.title), ["New", "Mid", "Old"])
    }

    func testCapsAndShowAll() {
        let rows = Array(1...10)
        XCTAssertEqual(PodcastsPageFilter.capped(rows, .follows, expanded: false).count, 8)
        XCTAssertEqual(PodcastsPageFilter.capped(rows, .follows, expanded: true).count, 10)
        XCTAssertEqual(PodcastsPageFilter.capped(rows, .newEpisodes, expanded: false).count, 5)
        XCTAssertEqual(PodcastsPageFilter.capped(rows, .hop2, expanded: false).count, 5)
        XCTAssertEqual(PodcastsPageFilter.capped(rows, .mentioned, expanded: false).count, 3)
        XCTAssertEqual(PodcastsPageFilter.capped(rows, .myShows, expanded: false).count, 10, "My shows has no cap")
        XCTAssertTrue(PodcastsPageFilter.hasMore(9, .follows))
        XCTAssertFalse(PodcastsPageFilter.hasMore(8, .follows), "exactly the cap: no Show all")
        XCTAssertFalse(PodcastsPageFilter.hasMore(50, .myShows))
    }
}
