import XCTest
@testable import MediaLogic

final class PodcastFeedTests: XCTestCase {
    /// A valid npub, built here so the checksum is real.
    private let npub = Bech32.encode(hrp: "npub", data: Data(repeating: 7, count: 32))!

    private func feed(channel: String, items: String = "", itunesPrefix: String = "itunes") -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0" xmlns:\(itunesPrefix)="http://www.itunes.com/dtds/podcast-1.0.dtd"
             xmlns:podcast="https://podcastindex.org/namespace/1.0"
             xmlns:content="http://purl.org/rss/1.0/modules/content/"
             xmlns:atom="http://www.w3.org/2005/Atom">
        <channel>
        \(channel)
        \(items)
        </channel>
        </rss>
        """
    }

    func testReadsShowAndEpisodes() throws {
        let xml = feed(channel: """
            <title>Bitcoin &amp; Friends</title>
            <link>https://show.example</link>
            <atom:link href="https://feeds.example/rss" rel="self"/>
            <description><![CDATA[A <b>weekly</b> show.]]></description>
            <language>en</language>
            <itunes:author>Host Name</itunes:author>
            <image><url>https://img.example/rss.jpg</url></image>
            <itunes:image href="https://img.example/itunes.jpg"/>
            <podcast:guid>917393e3-1b1e-5cef-ace4-edaa54e1f810</podcast:guid>
            <podcast:medium>Podcast</podcast:medium>
            <podcast:license>cc-by-4.0</podcast:license>
            <podcast:value type="lightning" method="keysend">
              <podcast:valueRecipient name="Host" type="node" address="02abc" split="90"/>
              <podcast:valueRecipient name="App" type="lnaddress" address="a@b.c" split="10" fee="true"/>
            </podcast:value>
            """, items: """
            <item>
              <title>Episode 2</title>
              <guid isPermaLink="false">https://show.example/ep/2/</guid>
              <pubDate>Tue, 17 Nov 2026 10:00:00 +0000</pubDate>
              <enclosure url="https://media.example/2.mp3" type="audio/mpeg" length="48000000"/>
              <itunes:duration>1:02:03</itunes:duration>
              <itunes:season>3</itunes:season>
              <itunes:episode>2</itunes:episode>
              <itunes:image href="https://img.example/2.jpg"/>
              <podcast:chapters url="https://show.example/2.json" type="application/json+chapters"/>
              <podcast:transcript url="https://show.example/2.vtt" type="text/vtt"/>
              <podcast:value type="lightning"><podcast:valueRecipient type="node" address="item" split="1"/></podcast:value>
              <itunes:summary>Summary only</itunes:summary>
            </item>
            <item>
              <title>Episode 1</title>
              <guid>ep-1</guid>
              <pubDate>Mon, 9 Nov 2026 10:00:00 GMT</pubDate>
              <enclosure url="https://media.example/1.mp3" type="audio/mpeg" length="0"/>
              <itunes:duration>3600</itunes:duration>
              <description>Plain description</description>
            </item>
            """)
        let f = try XCTUnwrap(PodcastFeedParser.parse(Data(xml.utf8), feedURL: "https://feeds.example/rss"))
        XCTAssertEqual(f.title, "Bitcoin & Friends")
        XCTAssertEqual(f.link, "https://show.example")
        XCTAssertEqual(f.summary, "A <b>weekly</b> show.")
        XCTAssertEqual(f.author, "Host Name")
        XCTAssertEqual(f.language, "en")
        XCTAssertEqual(f.imageURL, "https://img.example/itunes.jpg", "itunes:image wins over <image><url>")
        XCTAssertEqual(f.medium, "podcast")
        XCTAssertEqual(f.license, "cc-by-4.0")
        XCTAssertEqual(f.id, .show("917393e3-1b1e-5cef-ace4-edaa54e1f810"))
        XCTAssertFalse(f.isBlocked)
        XCTAssertEqual(f.valueRecipients.map(\.address), ["02abc", "a@b.c"], "item-level value is not the show's")
        XCTAssertEqual(f.valueRecipients.last?.isFee, true)
        XCTAssertEqual(f.valueRecipients.first?.split, 90)

        XCTAssertEqual(f.episodes.count, 2)
        let e2 = f.episodes[0]
        XCTAssertEqual(e2.title, "Episode 2")
        XCTAssertEqual(e2.podcastID, .episode("https://show.example/ep/2/"))
        XCTAssertEqual(e2.audioURL?.absoluteString, "https://media.example/2.mp3")
        XCTAssertEqual(e2.enclosureType, "audio/mpeg")
        XCTAssertEqual(e2.enclosureLength, 48_000_000)
        XCTAssertEqual(e2.duration, 3723)
        XCTAssertEqual(e2.season, 3)
        XCTAssertEqual(e2.episodeNumber, 2)
        XCTAssertEqual(e2.imageURL, "https://img.example/2.jpg")
        XCTAssertEqual(e2.chaptersURL, "https://show.example/2.json")
        XCTAssertEqual(e2.transcriptURL, "https://show.example/2.vtt")
        XCTAssertEqual(e2.summary, "Summary only")
        XCTAssertEqual(e2.published, Date(timeIntervalSince1970: 1_794_909_600))

        let e1 = f.episodes[1]
        XCTAssertNil(e1.enclosureLength, "length 0 means unknown")
        XCTAssertEqual(e1.duration, 3600)
        XCTAssertEqual(e1.summary, "Plain description")
        XCTAssertNotNil(e1.published, "GMT and a one-digit day still parse")
        XCTAssertEqual(f.playableEpisodes.map(\.title), ["Episode 2", "Episode 1"])
    }

    func testDerivesGUIDFromFeedURLWhenFeedHasNone() throws {
        let f = try XCTUnwrap(PodcastFeedParser.parse(Data(feed(channel: "<title>X</title>").utf8),
                                                      feedURL: "https://podnews.net/rss"))
        XCTAssertNil(f.declaredGUID)
        XCTAssertEqual(f.guid, "9b024349-ccf0-5f69-a609-6b82873eab3c")
        let noURL = try XCTUnwrap(PodcastFeedParser.parse(Data(feed(channel: "<title>X</title>").utf8)))
        XCTAssertNil(noURL.id)
    }

    func testItunesBlockBlocksShow() throws {
        let f = try XCTUnwrap(PodcastFeedParser.parse(Data(feed(channel: "<title>X</title><itunes:block>Yes</itunes:block>").utf8)))
        XCTAssertTrue(f.isBlocked)
    }

    func testUnboundedPodcastBlockBlocksButSluggedOneDoesNot() throws {
        let all = try XCTUnwrap(PodcastFeedParser.parse(Data(feed(channel: "<title>X</title><podcast:block>yes</podcast:block>").utf8)))
        XCTAssertTrue(all.isBlocked)
        let others = try XCTUnwrap(PodcastFeedParser.parse(Data(feed(channel: """
            <title>X</title><podcast:block id="google">yes</podcast:block><podcast:block id="amazon">yes</podcast:block>
            """).utf8)))
        XCTAssertFalse(others.isBlocked)
        let no = try XCTUnwrap(PodcastFeedParser.parse(Data(feed(channel: "<title>X</title><podcast:block>no</podcast:block>").utf8)))
        XCTAssertFalse(no.isBlocked)
    }

    func testBlockedOrSilentEpisodesAreNotPlayable() throws {
        let f = try XCTUnwrap(PodcastFeedParser.parse(Data(feed(channel: "<title>X</title>", items: """
            <item><title>Blocked</title><guid>b</guid><enclosure url="https://m/b.mp3"/><itunes:block>yes</itunes:block></item>
            <item><title>No audio</title><guid>n</guid></item>
            <item><title>FTP</title><guid>f</guid><enclosure url="ftp://m/f.mp3"/></item>
            <item><title>No guid</title><enclosure url="https://m/g.mp3"/></item>
            """).utf8)))
        XCTAssertEqual(f.episodes.count, 4)
        XCTAssertEqual(f.playableEpisodes.map(\.title), ["No guid"])
        XCTAssertNil(f.playableEpisodes[0].podcastID, "no <guid>: playable, but nothing to comment on")
    }

    func testOddITunesPrefixStillReads() throws {
        let f = try XCTUnwrap(PodcastFeedParser.parse(Data(feed(
            channel: "<title>X</title><it:author>Odd</it:author><it:block>yes</it:block>",
            itunesPrefix: "it").utf8)))
        XCTAssertEqual(f.author, "Odd")
        XCTAssertTrue(f.isBlocked)
    }

    func testNpubLinkOrder() throws {
        let other = Bech32.encode(hrp: "npub", data: Data(repeating: 9, count: 32))!
        let social = try XCTUnwrap(PodcastFeedParser.parse(Data(feed(channel: """
            <title>X</title>
            <description>find me at \(other)</description>
            <podcast:socialInteract protocol="nostr" accountId="\(npub)" uri="nostr:\(npub)"/>
            """).utf8)))
        XCTAssertEqual(social.linkedNpub, npub, "socialInteract beats the description")

        let person = try XCTUnwrap(PodcastFeedParser.parse(Data(feed(channel: """
            <title>X</title>
            <podcast:person href="https://example.com/\(other)">Not nostr</podcast:person>
            <podcast:person href="https://njump.me/\(npub)">Host</podcast:person>
            """).utf8)))
        XCTAssertEqual(person.linkedNpub, npub, "only nostr:/njump hrefs count")

        let owner = try XCTUnwrap(PodcastFeedParser.parse(Data(feed(channel: """
            <title>X</title><itunes:owner><itunes:name>Host \(npub.uppercased())</itunes:name></itunes:owner>
            """).utf8)))
        XCTAssertEqual(owner.linkedNpub, npub)
    }

    func testBadChecksumNpubIsIgnored() {
        var broken = npub
        broken.removeLast()
        broken.append(npub.hasSuffix("q") ? "p" : "q")
        XCTAssertNil(PodcastNostrLink.first(in: "x \(broken) y"))
        XCTAssertEqual(PodcastNostrLink.first(in: "x \(npub) y"), npub)
    }

    func testRejectsNonFeedsAndOversizeData() {
        XCTAssertNil(PodcastFeedParser.parse(Data("not xml".utf8)))
        XCTAssertNil(PodcastFeedParser.parse(Data("<html><body/></html>".utf8)))
        XCTAssertNil(PodcastFeedParser.parse(Data(count: PodcastFeedParser.maxFeedBytes + 1)))
    }

    func testDurationAndDateShapes() {
        XCTAssertEqual(PodcastFeedParser.seconds("62:03"), 3723)
        XCTAssertEqual(PodcastFeedParser.seconds("3600.7"), 3600)
        XCTAssertNil(PodcastFeedParser.seconds("1:2:3:4"))
        XCTAssertNil(PodcastFeedParser.seconds("abc"))
        XCTAssertNotNil(PodcastFeedParser.date("Tue, 17 Nov 2026 10:00:00 EST"))
        XCTAssertNotNil(PodcastFeedParser.date("17 Nov 2026 10:00:00 +0100"))
        XCTAssertNotNil(PodcastFeedParser.date("2026-11-17T10:00:00Z"))
        XCTAssertNil(PodcastFeedParser.date("yesterday"))
    }

    func testExternalEntitiesAreNotResolved() throws {
        let xml = """
        <?xml version="1.0"?>
        <!DOCTYPE rss [<!ENTITY x SYSTEM "file:///etc/hosts">]>
        <rss version="2.0"><channel><title>T&x;</title></channel></rss>
        """
        let f = PodcastFeedParser.parse(Data(xml.utf8))
        XCTAssertFalse(f?.title.contains("localhost") ?? false)
    }
}
