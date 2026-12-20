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
        XCTAssertNil(BoostNote(tags: tags.filter { $0.first != "r" },
                               content: "Just boosted 🎵 Song"), "no page to find it from")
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
}
