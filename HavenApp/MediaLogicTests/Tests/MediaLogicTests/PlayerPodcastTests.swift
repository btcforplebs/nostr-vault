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

    func testNostrShowPaysItsOwnKey() throws {
        let key = String(repeating: "ab", count: 32)
        let podcast = PlayerPodcast(show: .nostr(key.uppercased()), podcastID: episode, link: nil)
        let who = try XCTUnwrap(podcast.podcaster(linkedNpub: npub))
        XCTAssertEqual(who.pubkey, key, "the show's key, whatever a feed says")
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
}
