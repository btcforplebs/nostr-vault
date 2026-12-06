import XCTest
@testable import MediaLogic

/// The Podcasts page's search, split and cap rules. Android
/// `PodcastsPageFilterTest.kt` and web `podcasts-page-model.test.js` pin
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
        XCTAssertEqual(split.newShows.map(\.id), ["url:https://f-hop", "p:s-hop"])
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
        for shelf in [PodcastsPageSection.people, .newShows, .myShows] {
            XCTAssertEqual(PodcastsPageFilter.capped(rows, shelf, expanded: false).count, 10, "\(shelf) has no cap")
            XCTAssertFalse(PodcastsPageFilter.hasMore(50, shelf))
        }
        XCTAssertTrue(PodcastsPageFilter.hasMore(9, .follows))
        XCTAssertFalse(PodcastsPageFilter.hasMore(8, .follows), "exactly the cap: no Show all")
        XCTAssertEqual(PodcastsPageFilter.capped(rows, .boosted, expanded: false).count, 8)
        XCTAssertEqual(PodcastsPageSection.allCases, [.follows, .boosted, .people, .newShows, .newEpisodes, .myShows],
                       "page order, top to bottom")
    }
}
