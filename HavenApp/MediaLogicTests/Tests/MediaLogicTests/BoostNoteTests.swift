import XCTest
@testable import MediaLogic

final class BoostNoteTests: XCTestCase {
    /// The OnlyBoosts note from Logen's example (nevent … ced0b69e).
    private let content = """
    https://onlyboosts.social/assets/note-banner-boost-2026-12.png
    ⚡Just boosted 121 sats 📱 via OnlyBoosts Radio
    💬 "digging this track by @haleen"

    🎙️ Sense Of Awe • Sense Of Awe
    🎵 Sense Of Awe - Haleen
    https://onlyboosts.social/episode/ec63b782-0781-4268-bd47-753cc8467a81
    """
    private let tags: [[String]] = [
        ["t", "boost"], ["t", "podcast"], ["client", "OnlyBoosts Radio"],
        ["r", "https://onlyboosts.social/episode/ec63b782-0781-4268-bd47-753cc8467a81"],
        ["i", "podcast:guid:1d384fbd-19e7-593c-a236-b070b454c03b"], ["k", "podcast:guid"],
        ["i", "podcast:item:guid:ec63b782-0781-4268-bd47-753cc8467a81"], ["k", "podcast:item:guid"],
        ["amount", "121000"],
    ]
    private let page = URL(string: "https://onlyboosts.social/episode/ec63b782-0781-4268-bd47-753cc8467a81")!

    func testParsesTaggedOnlyBoostsNote() throws {
        let boost = try XCTUnwrap(BoostNote(tags: tags, content: content))
        XCTAssertEqual(boost.showGUID, "1d384fbd-19e7-593c-a236-b070b454c03b")
        XCTAssertEqual(boost.itemGUID, "ec63b782-0781-4268-bd47-753cc8467a81")
        XCTAssertEqual(boost.pageURL, page)
        XCTAssertEqual(boost.trackLine, "Sense Of Awe - Haleen")
        XCTAssertEqual(boost.showTitle, "Sense Of Awe")
        XCTAssertEqual(boost.episodeTitle, "Sense Of Awe")
        XCTAssertEqual(boost.label, "Sense Of Awe - Haleen")
        XCTAssertTrue(boost.owns(page))
        XCTAssertTrue(boost.owns(URL(string: "https://OnlyBoosts.social/episode/ec63b782-0781-4268-bd47-753cc8467a81/")!))
        XCTAssertFalse(boost.owns(URL(string: "https://onlyboosts.social/episode/other")!))
    }

    func testUntaggedNoteFallsBackToLines() throws {
        let boost = try XCTUnwrap(BoostNote(tags: [], content: content))
        XCTAssertNil(boost.showGUID)
        XCTAssertNil(boost.itemGUID)
        XCTAssertEqual(boost.pageURL, page, "the last non-image link in the text")
        XCTAssertEqual(boost.trackLine, "Sense Of Awe - Haleen")
    }

    func testOrdinaryNotesAreNotBoosts() {
        XCTAssertNil(BoostNote(tags: [], content: "Listening to 🎵 great stuff https://example.com"),
                     "no boost wording or tag")
        XCTAssertNil(BoostNote(tags: [["t", "boost"]], content: "Just boosted! https://example.com"),
                     "nothing to play")
        XCTAssertNil(BoostNote(tags: [["t", "boost"], ["i", "podcast:item:guid:x"]],
                               content: "Just boosted 🎵 Song"), "no page and no show GUID to find it from")
        XCTAssertNil(BoostNote(tags: [["i", "podcast:guid:abc"], ["k", "podcast:guid"]],
                               content: "Great show"), "a podcast tag with no sign of payment")
        XCTAssertNil(BoostNote.find(tags: [["t", "music"]], content: "Nice track https://example.com"))
        XCTAssertNil(BoostNote(tags: [["t", "boost"], ["r", "http://insecure.example/ep"]],
                               content: "🎵 Song"), "only https pages")
    }

    func testMatchesEpisodeByGUIDOrTitle() throws {
        let tagged = try XCTUnwrap(BoostNote(tags: tags, content: content))
        let right = PodcastEpisode(title: "Something else", guid: "ec63b782-0781-4268-bd47-753cc8467a81")
        let wrongGUID = PodcastEpisode(title: "Sense Of Awe", guid: "other")
        XCTAssertTrue(tagged.matches(right))
        XCTAssertFalse(tagged.matches(wrongGUID), "a GUID note never matches by title")

        let untagged = try XCTUnwrap(BoostNote(tags: [], content: content))
        XCTAssertTrue(untagged.matches(PodcastEpisode(title: "Sense Of Awe", guid: "x")))
        XCTAssertTrue(untagged.matches(PodcastEpisode(title: "sense of awe", guid: nil)))
        XCTAssertFalse(untagged.matches(PodcastEpisode(title: "Sense", guid: nil)))
    }

    func testShowMustCarryTheNotesGUID() throws {
        let boost = try XCTUnwrap(BoostNote(tags: tags, content: content))
        var feed = PodcastFeed(title: "Sense Of Awe")
        feed.declaredGUID = "1D384FBD-19E7-593C-A236-B070B454C03B"
        XCTAssertTrue(boost.isShow(feed))
        feed.declaredGUID = "someone-elses-show"
        XCTAssertFalse(boost.isShow(feed), "a page can't point the row at another feed")
        feed.declaredGUID = nil
        feed.feedURL = "https://feeds.example/show.xml"
        XCTAssertFalse(boost.isShow(feed))
    }

    func testFeedLinkOnPage() {
        let html = """
        <head><link rel="icon" href="/x.png">
        <link rel="alternate" type="application/rss+xml" title="Sense Of Awe" href="https://feeds.fountain.fm/Y3LcNBS2ko70VB7pwefK" />
        </head>
        """
        XCTAssertEqual(BoostPageFeedLink.feedURL(inHTML: html, page: page)?.absoluteString,
                       "https://feeds.fountain.fm/Y3LcNBS2ko70VB7pwefK")
        let relative = "<link href='/feed.xml' type='application/rss+xml' rel='alternate'>"
        XCTAssertEqual(BoostPageFeedLink.feedURL(inHTML: relative, page: page)?.absoluteString,
                       "https://onlyboosts.social/feed.xml")
        let insecure = "<link rel=\"alternate\" type=\"application/rss+xml\" href=\"http://feeds.example/x\">"
        XCTAssertNil(BoostPageFeedLink.feedURL(inHTML: insecure, page: page))
        XCTAssertNil(BoostPageFeedLink.feedURL(inHTML: "<link rel=\"stylesheet\" href=\"a.css\">", page: page))
    }

    func testFeedGUIDBoundToURL() {
        // Logen's example: Fountain declares the UUIDv5 of its own URL.
        var real = PodcastFeed(title: "Sense Of Awe")
        real.declaredGUID = "1d384fbd-19e7-593c-a236-b070b454c03b"
        XCTAssertTrue(real.guidIsBound(toURL: "https://feeds.fountain.fm/Y3LcNBS2ko70VB7pwefK"))
        // The same claim from another URL is only a claim (Tron's spoof).
        XCTAssertFalse(real.guidIsBound(toURL: "https://a.evil.example/feed"))
        var bare = PodcastFeed(title: "No GUID")
        bare.declaredGUID = nil
        XCTAssertTrue(bare.guidIsBound(toURL: "https://a.evil.example/feed"), "its GUID is derived from the URL")
    }

    func testPageImage() {
        let html = """
        <meta http-equiv="Content-Security-Policy" content="default-src 'self'">
        <meta property="og:image" content="https://feeds.fountain.fm/x/cover.jpg" />
        """
        XCTAssertEqual(BoostPageFeedLink.imageURL(inHTML: html, page: page)?.absoluteString,
                       "https://feeds.fountain.fm/x/cover.jpg")
        XCTAssertNil(BoostPageFeedLink.imageURL(inHTML: "<meta property=\"og:image\" content=\"http://x/y.jpg\">", page: page))
    }

    // MARK: - The PC 2.0 tag contract (RESEARCH/PC20_ONLYBOOSTS_BOOSTMEBITCH.md §3)

    /// Boost Me Bitch, signed out: show only (an album), `r` to a page that
    /// names no feed, the page in the text without "https://".
    func testBoostMeBitchShowOnlyNote() throws {
        let tags: [[String]] = [
            ["i", "podcast:guid:14161bc7-6290-4ecf-b516-c52cd28f6025", "https://www.boostmebitch.com/?podcast=14161bc7-6290-4ecf-b516-c52cd28f6025"],
            ["k", "podcast:guid"],
            ["r", "https://www.boostmebitch.com/?podcast=14161bc7-6290-4ecf-b516-c52cd28f6025"],
            ["imeta", "url https://www.boostmebitch.com/api/og/boost.png?sats=333", "m image/png", "dim 1200x300"],
            ["amount", "333000"], ["client", "BoostMeBitch"], ["t", "boostagram"], ["t", "value4value"],
        ]
        let content = """
        ⚡ Boost ⚡

        boostmebitch.com user boosted 333 sats to RevDoc Presents: 1996 Buick Roadmaster, Gold by Reverend Doctor Phifer via BoostMeBitch

        www.boostmebitch.com/?album=14161bc7-6290-4ecf-b516-c52cd28f6025

        https://www.boostmebitch.com/api/og/boost.png?sats=333
        """
        let boost = try XCTUnwrap(BoostNote.find(tags: tags, content: content))
        XCTAssertEqual(boost.showGUID, "14161bc7-6290-4ecf-b516-c52cd28f6025")
        XCTAssertNil(boost.itemGUID)
        XCTAssertTrue(boost.showOnly)
        XCTAssertEqual(boost.label, "RevDoc Presents: 1996 Buick Roadmaster, Gold by Reverend Doctor Phifer")
        XCTAssertEqual(boost.pageURL?.absoluteString, "https://www.boostmebitch.com/?podcast=14161bc7-6290-4ecf-b516-c52cd28f6025")
        let tracks = [PodcastEpisode(title: "Track 1", guid: "t1"), PodcastEpisode(title: "Track 2", guid: "t2")]
        XCTAssertEqual(boost.item(in: tracks)?.guid, "t1", "a show-only boost plays the first item")
        XCTAssertFalse(boost.matches(tracks[1]))
    }

    /// Fountain: item first, `k` before `i`, no amount, no `t`; the receipt
    /// is quoted in the text only.
    func testFountainItemFirstNote() throws {
        let tags: [[String]] = [
            ["k", "podcast:item:guid"], ["i", "podcast:item:guid:ITEM-1", "https://fountain.fm/episode/1zJJ5FN3A9afzTezYx1D"],
            ["k", "podcast:guid"], ["i", "podcast:guid:SHOW-1", "https://fountain.fm/show/51hgGerqfMRRaqT5npXx"],
        ]
        let content = "V4V\n\nhttps://fountain.fm/episode/1zJJ5FN3A9afzTezYx1D\n\nnostr:nevent1qvzqqqpxqupz"
        let boost = try XCTUnwrap(BoostNote.find(tags: tags, content: content))
        XCTAssertEqual(boost.showGUID, "SHOW-1")
        XCTAssertEqual(boost.itemGUID, "ITEM-1")
        XCTAssertEqual(boost.pageURL?.absoluteString, "https://fountain.fm/episode/1zJJ5FN3A9afzTezYx1D",
                       "the item's hint before the show's")
        XCTAssertTrue(boost.owns(URL(string: "https://fountain.fm/episode/1zJJ5FN3A9afzTezYx1D")!))
        XCTAssertNil(boost.label)
        XCTAssertFalse(boost.showOnly)
        XCTAssertNil(BoostNote(tags: tags, content: "V4V"), "no sign of payment at all")
    }

    /// The spec's order with a song and playlist after the boosted pair,
    /// and MSP 2.0's publisher tag: the first pair wins.
    func testFirstPairWinsAndPublisherIsSkipped() throws {
        let tags: [[String]] = [
            ["i", "podcast:publisher:guid:PUB"], ["k", "podcast:publisher:guid"],
            ["i", "podcast:guid:EPISODE-SHOW"], ["k", "podcast:guid"],
            ["i", "podcast:item:guid:EPISODE"], ["k", "podcast:item:guid"],
            ["i", "podcast:guid:SONG-FEED"], ["i", "podcast:item:guid:SONG"],
            ["i", "podcast:guid:PLAYLIST"],
            ["amount", "100000"],
        ]
        let content = "⚡ Boost ⚡\n\nReed boosted 100 sats → Various & Assorted\n📻 Slept Til Tuesday (Demo)"
        let boost = try XCTUnwrap(BoostNote.find(tags: tags, content: content))
        XCTAssertEqual(boost.showGUID, "EPISODE-SHOW")
        XCTAssertEqual(boost.itemGUID, "EPISODE")
        XCTAssertEqual(boost.label, "Various & Assorted")
        XCTAssertNil(boost.pageURL)
    }

    func testSentenceTarget() {
        XCTAssertEqual(BoostNote.sentenceTarget(in: "rev.hodl boosted 121 sats to Sing For You by The Doerfels from ITDV music playlist via BoostMeBitch"),
                       "Sing For You by The Doerfels")
        XCTAssertEqual(BoostNote.sentenceTarget(in: "Alice boosted 1 sat to Show"), "Show")
        XCTAssertNil(BoostNote.sentenceTarget(in: "⚡Just boosted 420 sats 📱 via OnlyBoosts Radio"))
    }

    // MARK: - Podcast Index

    func testPodcastIndexCredentialsAndHeaders() throws {
        XCTAssertNil(PodcastIndexAPI.Credentials(key: "", secret: "s"))
        XCTAssertNil(PodcastIndexAPI.Credentials(key: "$(PODCAST_INDEX_KEY)", secret: "$(PODCAST_INDEX_SECRET)"),
                     "an unset build setting")
        XCTAssertNil(PodcastIndexAPI.Credentials(key: "REPLACE_ME", secret: "REPLACE_ME"))
        let c = try XCTUnwrap(PodcastIndexAPI.Credentials(key: "KEY", secret: "SECRET"))
        let h = PodcastIndexAPI.headers(c, now: Date(timeIntervalSince1970: 1_700_000_000), userAgent: "NostrVault/3.5")
        XCTAssertEqual(h["X-Auth-Key"], "KEY")
        XCTAssertEqual(h["X-Auth-Date"], "1700000000")
        XCTAssertEqual(h["User-Agent"], "NostrVault/3.5")
        // printf 'KEYSECRET1700000000' | shasum -a 1
        XCTAssertEqual(h["Authorization"], "5f8983664e541a83aaae7f3a47f1957fbca48aec")
    }

    func testPodcastIndexByGUID() {
        XCTAssertEqual(PodcastIndexAPI.byGUIDURL("14161bc7-6290-4ecf-b516-c52cd28f6025")?.absoluteString,
                       "https://api.podcastindex.org/api/1.0/podcasts/byguid?guid=14161bc7-6290-4ecf-b516-c52cd28f6025")
        XCTAssertNil(PodcastIndexAPI.byGUIDURL("a&b=c"), "only GUID characters go in the URL")
        XCTAssertNil(PodcastIndexAPI.byGUIDURL(""))

        let reply = Data("""
        {"status":"true","feed":{"id":1,"podcastGuid":"14161BC7-6290-4ecf-b516-c52cd28f6025",
         "url":"https://feeds.example/album.xml","title":"RevDoc Presents",
         "artwork":"https://img.example/a.jpg","image":"http://img.example/b.jpg"}}
        """.utf8)
        let show = PodcastIndexAPI.show(in: reply, guid: "14161bc7-6290-4ecf-b516-c52cd28f6025")
        XCTAssertEqual(show?.feedURL.absoluteString, "https://feeds.example/album.xml")
        XCTAssertEqual(show?.artworkURL?.absoluteString, "https://img.example/a.jpg")
        XCTAssertEqual(show?.title, "RevDoc Presents")
        XCTAssertNil(PodcastIndexAPI.show(in: reply, guid: "another-guid"), "filed under another GUID")
        let http = Data(#"{"feed":{"podcastGuid":"g","url":"http://feeds.example/x.xml"}}"#.utf8)
        XCTAssertNil(PodcastIndexAPI.show(in: http, guid: "g"), "https feeds only")
        XCTAssertNil(PodcastIndexAPI.show(in: Data(#"{"status":"true","feed":[]}"#.utf8), guid: "g"), "no match")
    }
}
