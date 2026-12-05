import XCTest
@testable import MediaLogic

final class PodcastDiscoveryTests: XCTestCase {
    private func key(_ c: Character) -> String { String(repeating: c, count: 64) }
    private lazy var me = key("0")
    private lazy var follow = key("1")
    private lazy var hop2 = key("2")
    private lazy var stranger = key("3")
    private lazy var showKey = key("4")
    private lazy var blockedKey = key("5")

    private var web: WebGate.Web {
        WebGate.Web(own: [me], web: [follow], loose: [hop2], blocked: [blockedKey])
    }

    private var serial = 0
    private func ev(_ kind: Int, by pubkey: String, at t: Int64 = 1_000, tags: [[String]] = [],
                    content: String = "", id: String? = nil) -> PodcastDiscoveryEvent {
        serial += 1
        return PodcastDiscoveryEvent(id: id ?? "ev\(serial)", pubkey: pubkey, createdAt: t,
                                     kind: kind, tags: tags, content: content)
    }

    private func fountainNote(by pubkey: String, episode: String, show: String = "show-guid",
                              client: String = "Fountain", at t: Int64 = 1_000) -> PodcastDiscoveryEvent {
        ev(1, by: pubkey, at: t, tags: [
            ["i", "podcast:item:guid:\(episode)", "https://fountain.fm/episode/\(episode)"],
            ["k", "podcast:item:guid"],
            ["i", "podcast:guid:\(show)", "https://fountain.fm/show/x"],
            ["k", "podcast:guid"],
            ["client", client],
        ], content: "Listening to this")
    }

    // MARK: - Gate

    func testOnlyWebAndHop2CountAndWebRanksFirst() {
        var index = PodcastDiscoveryIndex()
        index.ingest([
            fountainNote(by: stranger, episode: "s"),
            fountainNote(by: hop2, episode: "h"),
            fountainNote(by: follow, episode: "f"),
            fountainNote(by: blockedKey, episode: "f"),
        ])
        let r = index.result(in: web)
        XCTAssertEqual(r.mentions.map(\.podcastID), [.episode("f"), .episode("h")])
        XCTAssertEqual(r.mentions[0].people.ring, .web)
        XCTAssertEqual(r.mentions[0].people.pubkeys, [follow], "a blocked person adds nothing")
        XCTAssertEqual(r.mentions[1].people.ring, .circle)
        XCTAssertEqual(r.mentions[0].showID, .show("show-guid"))
        XCTAssertEqual(r.mentions[0].hint, "https://fountain.fm/episode/f")
    }

    func testRejudgesWithoutRefetchWhenTheWebChanges() {
        var index = PodcastDiscoveryIndex()
        index.ingest(fountainNote(by: stranger, episode: "s"))
        XCTAssertTrue(index.result(in: web).mentions.isEmpty)
        let wider = WebGate.Web(own: [me], web: [follow, stranger])
        XCTAssertEqual(index.result(in: wider).mentions.map(\.podcastID), [.episode("s")])
    }

    func testCircleOnlyRowsAreRationed() {
        var index = PodcastDiscoveryIndex()
        for n in 0..<30 { index.ingest(fountainNote(by: hop2, episode: "h\(n)")) }
        let r = index.result(in: web)
        // capLoose: one row per author for hop-3/loose rows.
        XCTAssertEqual(r.mentions.count, 1)
    }

    func testMoreMentionersRankHigher() {
        var index = PodcastDiscoveryIndex()
        let other = key("6")
        index.ingest([fountainNote(by: follow, episode: "one", at: 2_000),
                      fountainNote(by: follow, episode: "two", at: 1_000),
                      fountainNote(by: other, episode: "two", at: 1_000)])
        let r = index.result(in: WebGate.Web(own: [me], web: [follow, other]))
        XCTAssertEqual(r.mentions.map(\.podcastID), [.episode("two"), .episode("one")])
        XCTAssertEqual(r.mentions[0].people.count, 2)
        XCTAssertEqual(r.mentions[0].noteIds.count, 2)
    }

    // MARK: - Spam

    func testBoostBotsAndJunkAreDropped() {
        var index = PodcastDiscoveryIndex()
        index.ingest([
            fountainNote(by: follow, episode: "a", client: "BoostMeBuddy"),
            fountainNote(by: follow, episode: "b", client: "Boostr_Bot"),
            fountainNote(by: follow, episode: "c", client: "bullishBoosts"),
            fountainNote(by: follow, episode: "d", client: "SomeNewBoostThing"),
            fountainNote(by: follow, episode: "e", client: "localbitcoiners"),
            fountainNote(by: follow, episode: "ffffffff-ffff-ffff-ffff-ffffffffffff"),
            ev(1, by: follow, tags: [["i", "podcast:item:guid:g"], ["r", "https://example.com/x"]]),
            fountainNote(by: follow, episode: "real"),
        ])
        XCTAssertEqual(index.result(in: web).mentions.map(\.podcastID), [.episode("real")])
    }

    func testShowOnlyNoteMentionsTheShow() {
        var index = PodcastDiscoveryIndex()
        index.ingest(ev(1, by: follow, tags: [["i", "podcast:guid:abc"], ["k", "podcast:guid"]]))
        let m = index.result(in: web).mentions
        XCTAssertEqual(m.map(\.podcastID), [.show("abc")])
        XCTAssertNil(m[0].showID)
    }

    // MARK: - 10054

    func testFavoritesGiveFeedsAndShowsNewestListWins() {
        var index = PodcastDiscoveryIndex()
        index.ingest(ev(10054, by: follow, at: 1, tags: [["url", "https://old.example/rss"]]))
        index.ingest(ev(10054, by: follow, at: 2, tags: [
            ["d", "favorite-podcasts"],
            ["url", "https://feeds.libsyn.com/587535/rss"],
            ["url", "https://some.host/show-page-not-feed-looking"],
            ["url", "javascript:alert(1)"],
            ["p", showKey],
            ["p", blockedKey],
            ["p", "not-a-key"],
        ]))
        let r = index.result(in: web)
        XCTAssertEqual(Set(r.feeds.map(\.url)),
                       ["https://feeds.libsyn.com/587535/rss", "https://some.host/show-page-not-feed-looking"],
                       "a chosen url counts even when it doesn't look like a feed; the older list is gone")
        XCTAssertEqual(r.feeds.first?.sources, [.favorites])
        XCTAssertEqual(r.shows.map(\.pubkey), [showKey])
    }

    // MARK: - NIP-F4 and podstr

    func testListedNativeShowGetsMetaAndEpisodesEvenWhenItsKeyIsOutside() {
        var index = PodcastDiscoveryIndex()
        index.ingest([
            ev(10054, by: follow, tags: [["p", showKey]]),
            ev(10154, by: showKey, tags: [["title", "Buidlberg"], ["description", "Crypto."],
                                          ["image", "https://img/a.png"], ["website", "https://w"],
                                          ["p", key("9"), "host"]]),
            ev(54, by: showKey, at: 5, tags: [
                ["title", "#33"], ["audio", "https://aether.example/33.mp3", "audio/mpeg", "3735353"],
                ["duration", "311"], ["published_at", "1795892964"],
                ["i", "podcast:item:guid:https://aether.example/ep/33"],
                ["r", "https://aether.example/buidlberg/33-page/"],
            ]),
            ev(54, by: showKey, tags: [["title", "no audio"]]),
        ])
        let r = index.result(in: web)
        XCTAssertEqual(r.shows.count, 1)
        let s = r.shows[0]
        XCTAssertEqual(s.title, "Buidlberg")
        XCTAssertEqual(s.hosts, [], "key 9 never listed the show back")
        XCTAssertEqual(s.claimedHosts, [key("9")])
        XCTAssertEqual(s.episodes.count, 1)
        let e = s.episodes[0]
        XCTAssertEqual(e.audioURL, "https://aether.example/33.mp3")
        XCTAssertEqual(e.mimeType, "audio/mpeg")
        XCTAssertEqual(e.byteSize, 3_735_353)
        XCTAssertEqual(e.duration, 311)
        XCTAssertEqual(e.published, 1_795_892_964)
        XCTAssertEqual(e.podcastIDs, [.episode("https://aether.example/ep/33")])
        XCTAssertTrue(r.feeds.isEmpty, "an episode web page is not a feed")
    }

    func testNativeShowFromStrangerWithNoListingIsHiddenButHostedByFollowIsShown() {
        var index = PodcastDiscoveryIndex()
        index.ingest([ev(10154, by: showKey, tags: [["title", "X"]]),
                      ev(54, by: showKey, tags: [["audio", "https://a/1.mp3"]])])
        XCTAssertTrue(index.result(in: web).shows.isEmpty)
        index.ingest(ev(10154, by: showKey, at: 2_000, tags: [["title", "X"], ["p", follow, "host"]]))
        XCTAssertTrue(index.result(in: web).shows.isEmpty, "a host claim the follow never made lifts nothing")
        index.ingest(ev(10064, by: follow, tags: [["p", showKey]]))
        XCTAssertEqual(index.result(in: web).shows.map(\.title), ["X"])
        XCTAssertEqual(index.result(in: web).shows.first?.hosts, [follow])
    }

    // MARK: - Host claims (F4: a 10154 host is checked against 10064/10164)

    func testFakeHostClaimDoesNotPassTheGate() {
        var index = PodcastDiscoveryIndex()
        index.ingest([ev(10154, by: showKey, tags: [["title", "Spoof"], ["p", follow, "host"]]),
                      ev(54, by: showKey, tags: [["audio", "https://a/1.mp3"]]),
                      // The follow lists some other show, not this one.
                      ev(10064, by: follow, tags: [["p", stranger]])])
        XCTAssertTrue(index.result(in: web).shows.isEmpty)
        XCTAssertEqual(index.namedHosts, [follow])
    }

    func testEitherKindVerifiesAndTheNewestAcrossBothWins() {
        var index = PodcastDiscoveryIndex()
        index.ingest([ev(10154, by: showKey, tags: [["title", "X"], ["p", follow, "host"]]),
                      ev(54, by: showKey, tags: [["audio", "https://a/1.mp3"]]),
                      ev(10164, by: follow, at: 1_000, tags: [["p", showKey]])])
        XCTAssertEqual(index.result(in: web).shows.first?.hosts, [follow], "10164 alone verifies")
        // A newer 10064 without the show (an app that only knows 10064 removed it).
        index.ingest(ev(10064, by: follow, at: 2_000, tags: []))
        XCTAssertTrue(index.result(in: web).shows.isEmpty, "the newer removal wins across kinds")
        // An older 10164 that still lists it changes nothing.
        index.ingest(ev(10164, by: follow, at: 1_500, tags: [["p", showKey]]))
        XCTAssertTrue(index.result(in: web).shows.isEmpty)
    }

    func testHostClaimsAloneAreNotShows() {
        var index = PodcastDiscoveryIndex()
        index.ingest(ev(10064, by: follow, tags: [["p", showKey]]))
        XCTAssertTrue(index.result(in: web).shows.isEmpty)
    }

    func testEditedEpisodeKeepsNewestPerItemGUID() {
        var index = PodcastDiscoveryIndex()
        let guid = ["i", "podcast:item:guid:ep-1"]
        index.ingest([ev(10054, by: follow, tags: [["p", showKey]]),
                      ev(54, by: showKey, at: 1, tags: [["title", "Old"], ["audio", "https://a/1.mp3"], guid]),
                      ev(54, by: showKey, at: 3, tags: [["title", "New"], ["audio", "https://a/1.mp3"], guid]),
                      ev(54, by: showKey, at: 2, tags: [["title", "Mid"], ["audio", "https://a/1.mp3"], guid]),
                      ev(54, by: showKey, at: 2, tags: [["title", "Other"], ["audio", "https://a/2.mp3"]])])
        let titles = index.result(in: web).shows.first?.episodes.map(\.title)
        XCTAssertEqual(titles, ["New", "Other"])
        let built = PodcastNostrShowBuilder.show(pubkey: showKey, events: [
            ev(54, by: showKey, at: 1, tags: [["title", "Old"], ["audio", "https://a/1.mp3"], guid]),
            ev(54, by: showKey, at: 3, tags: [["title", "New"], ["audio", "https://a/1.mp3"], guid]),
        ])
        XCTAssertEqual(built.episodes.map(\.title), ["New"])
    }

    func testBuilderSplitsVerifiedAndClaimedHosts() {
        let s = PodcastNostrShowBuilder.show(pubkey: showKey, events: [
            ev(10154, by: showKey, tags: [["p", follow, "host"], ["p", hop2, "cohost"]]),
            ev(10164, by: hop2, tags: [["p", showKey]]),
        ])
        XCTAssertEqual(s.hosts, [hop2])
        XCTAssertEqual(s.claimedHosts, [follow])
    }

    func testPodstrNeedsAudioAndKeepsNewestPerAddress() {
        var index = PodcastDiscoveryIndex()
        index.ingest([
            // xray reuses 30054 for assessments: no audio, not an episode.
            ev(30054, by: follow, tags: [["d", "assess:1"], ["r", "https://www.youtube.com/watch?v=x"]]),
            ev(30054, by: follow, at: 1, tags: [["d", "ep1"], ["title", "Old"], ["audio", "https://nostr.download/a.m4a", "audio/mp4"]]),
            ev(30054, by: follow, at: 2, tags: [["d", "ep1"], ["title", "Test"], ["audio", "https://nostr.download/a.m4a", "audio/mp4"],
                                                ["pubdate", "Sun, 18 Oct 2026 15:35:43 GMT"], ["duration", "8"]]),
        ])
        let shows = index.result(in: web).shows
        XCTAssertEqual(shows.count, 1)
        XCTAssertEqual(shows[0].episodes.map(\.title), ["Test"])
        XCTAssertEqual(shows[0].episodes[0].dTag, "ep1")
        XCTAssertEqual(shows[0].episodes[0].duration, 8)
        XCTAssertEqual(shows[0].episodes[0].published, 1_792_337_743)
    }

    // MARK: - RSS links

    func testFeedLinksFromRTagsAndText() {
        var index = PodcastDiscoveryIndex()
        index.ingest(ev(1, by: follow, tags: [["r", "https://serve.podhome.fm/rss/43a4"], ["r", "https://example.com/rss"]],
                        content: "New show! https://anchor.fm/s/abc/podcast/rss, and https://feeds.example.org/show.xml#top also https://cdn.example/ep.mp3"))
        let urls = index.result(in: web).feeds.map(\.url)
        XCTAssertEqual(Set(urls), ["https://serve.podhome.fm/rss/43a4", "https://anchor.fm/s/abc/podcast/rss",
                                   "https://feeds.example.org/show.xml"])
    }

    func testFeedLinkHeuristic() {
        XCTAssertNotNil(PodcastFeedLink.feedURL("https://feeds.megaphone.fm/PHTE1735028597"))
        XCTAssertNotNil(PodcastFeedLink.feedURL("https://www.spreaker.com/show/5828320/episodes/feed"))
        XCTAssertNotNil(PodcastFeedLink.feedURL("https://sasquatchchronicles.libsyn.com/rss"))
        XCTAssertNil(PodcastFeedLink.feedURL("https://fountain.fm/episode/EaHB9ck33Gty4DwIfzNX"))
        XCTAssertNil(PodcastFeedLink.feedURL("https://feeds.fountain.fm/x/ORIGINAL.mp3"))
        XCTAssertNil(PodcastFeedLink.feedURL("ftp://feeds.example/rss"))
    }

    func testRealLiveShapes() {
        // Captured from relay.primal.net 2026-12-01 (trimmed).
        XCTAssertTrue(PodcastSpamFilter.isBotClient("BoostMeBitch"))
        XCTAssertFalse(PodcastSpamFilter.isBotClient("Fountain"))
        XCTAssertFalse(PodcastSpamFilter.isFakeGUID("917393e3-1b1e-5cef-ace4-edaa54e1f810"))
        XCTAssertTrue(PodcastSpamFilter.isFakeGUID("gggggggg-gggg"))
        XCTAssertFalse(PodcastSpamFilter.isFakeGUID("f"), "short GUIDs are not judged")
    }
}
