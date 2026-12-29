import XCTest
@testable import MediaLogic

/// Audio plan B8 follow-up: who the player's zap pays for an episode, and
/// what it names. Pure rules; nothing signs, posts or pays.
final class PlayerPodcastTests: XCTestCase {
    private let npub = "npub180cvv07tjdrrgpa0j7j7tmnyl2yr6yr7l8j4s3evf6u64th6gkwsyjh6w6"
    private let episode = PodcastID.episode("https://show.example/episodes/42/")

    func testRSSShowPaysTheNpubItsFeedNamesAsLinkedByTheFeed() throws {
        let podcast = PlayerPodcast(show: .feed("https://show.example/feed.xml"), podcastID: episode,
                                    link: "https://show.example/42")
        let who = try XCTUnwrap(podcast.podcaster(linkedNpub: npub))
        XCTAssertEqual(who.pubkey, AudioZapRecipient.podcasterHex(npub: npub))
        XCTAssertTrue(who.linkedByFeed, "a feed's own claim, never verified")
        XCTAssertEqual(podcast.feedURL, "https://show.example/feed.xml")
    }

    func testRSSShowWithNoOrBadNpubHasNoZap() {
        let podcast = PlayerPodcast(show: .feed("https://show.example/feed.xml"), podcastID: episode, link: nil)
        XCTAssertNil(podcast.podcaster(linkedNpub: nil))
        XCTAssertNil(podcast.podcaster(linkedNpub: String(npub.dropLast()) + "x"), "bad checksum")
        XCTAssertNil(podcast.podcaster(linkedNpub: "nsec1qqqq"))
    }

    /// Tron M1 (F4 review): a Nostr show pays its verified host, never the
    /// show key, whose kind 0 a leaked key could edit.
    func testNostrShowPaysItsVerifiedHostNotItsOwnKey() throws {
        let key = String(repeating: "ab", count: 32)
        let host = String(repeating: "cd", count: 32)
        let podcast = PlayerPodcast(show: .nostr(key.uppercased()), podcastID: episode, link: nil)
        XCTAssertNil(podcast.podcaster(linkedNpub: npub), "no verified host: nobody, whatever a feed says")
        XCTAssertNil(podcast.podcaster(linkedNpub: nil, verifiedHosts: [key]), "the show key itself never")
        let who = try XCTUnwrap(podcast.podcaster(linkedNpub: npub, verifiedHosts: [key, host.uppercased()]))
        XCTAssertEqual(who.pubkey, host)
        XCTAssertFalse(who.linkedByFeed)
        XCTAssertNil(podcast.feedURL)
        XCTAssertNil(PlayerPodcast(show: .nostr("not-a-key"), podcastID: nil, link: nil).podcaster(linkedNpub: nil))
    }

    func testZapNamesTheEpisodeWithNIP73Tags() {
        let podcast = PlayerPodcast(show: .feed("https://show.example/feed.xml"), podcastID: episode,
                                    link: "https://show.example/42")
        XCTAssertEqual(podcast.zapItem.tags, [
            ["i", "podcast:item:guid:https://show.example/episodes/42/", "https://show.example/42"],
            ["k", "podcast:item:guid"],
        ])
        XCTAssertEqual(PlayerPodcast(show: .feed("u"), podcastID: nil, link: nil).zapItem.tags, [],
                       "no guid: the zap names only the person")
    }

    /// Hidden bug hunt, pages 19: the show and episode pages zapped a Nostr show's own key, which
    /// Tron's M1 rules out. They now ask the same `podcaster` rule as the player, tested above.
    func testThePagesPayWhoThePlayerPays() throws {
        let row = try String(contentsOf: ZapPendingTests.appFile("Views/Podcasts/PodcasterZapRow.swift"), encoding: .utf8)
        XCTAssertTrue(row.contains("podcast.podcaster(linkedNpub: linkedNpub, verifiedHosts:"))
        XCTAssertTrue(row.contains("AudioZapPill(pubkey: who.pubkey"))
        XCTAssertFalse(row.contains("pubkey: showKey"))
        let episode = try String(contentsOf: ZapPendingTests.appFile("Views/Podcasts/PodcastEpisodePage.swift"), encoding: .utf8)
        XCTAssertTrue(episode.contains("await shows.load(key)"), "the hosts are loaded even when the show page was never opened")
        for page in ["PodcastShowPage", "PodcastEpisodePage"] {
            let text = try String(contentsOf: ZapPendingTests.appFile("Views/Podcasts/\(page).swift"), encoding: .utf8)
            XCTAssertTrue(text.contains("PodcasterZapRow(podcast: PlayerPodcast("), page)
            XCTAssertFalse(text.contains("AudioZapPill("), page)
        }
    }
}
