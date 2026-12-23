import XCTest
@testable import MediaLogic

final class PodcastSubscriptionTests: XCTestCase {
    private let show = String(repeating: "ab", count: 32)

    // MARK: - Items

    func testReadsURLAndPItemsAndKeepsOtherTags() {
        let tags = [["url", "https://feeds.example.com/a.xml"], ["p", show.uppercased()],
                    ["alt", "Favorite podcasts"], ["p", "nothex"], ["url", "mailto:x"]]
        let list = PodcastSubscriptionList.read(tags: tags, privateTags: nil)
        XCTAssertEqual(list.publicItems, [.feed("https://feeds.example.com/a.xml"), .show(show)])
        XCTAssertEqual(list.otherPublicTags, [["alt", "Favorite podcasts"], ["p", "nothex"], ["url", "mailto:x"]])
        XCTAssertTrue(list.privateItems.isEmpty)
    }

    func testSameFeedSpelledTwiceIsOneItem() {
        let tags = [["url", "https://Feeds.Example.com/a.xml/"]]
        let list = PodcastSubscriptionList.read(tags: tags, privateTags: [["url", "https://feeds.example.com/a.xml"]])
        XCTAssertEqual(list.all.count, 1)
        XCTAssertTrue(list.contains(.feed("HTTPS://feeds.example.com/a.xml")))
    }

    func testFeedURLAcceptsPodcastAppSchemes() {
        XCTAssertEqual(PodcastSubscription.feedURL(" feed://x.com/rss "), "https://x.com/rss")
        XCTAssertEqual(PodcastSubscription.feedURL("feed:https://x.com/rss"), "https://x.com/rss")
        XCTAssertEqual(PodcastSubscription.feedURL("itpc://x.com/rss"), "https://x.com/rss")
        XCTAssertNil(PodcastSubscription.feedURL("not a link"))
        XCTAssertNil(PodcastSubscription.feedURL("javascript:alert(1)"))
    }

    // MARK: - Private part

    func testPrivateTagsParse() {
        XCTAssertEqual(PodcastSubscriptionList.privateTags(plaintext: "[]"), [])
        XCTAssertNil(PodcastSubscriptionList.privateTags(plaintext: ""), "blank is a signer that didn't answer")
        XCTAssertEqual(PodcastSubscriptionList.privateTags(plaintext: #"[["url","https://a.com/f"]]"#),
                       [["url", "https://a.com/f"]])
        // Not a tag array: unreadable, so a write never replaces it.
        XCTAssertNil(PodcastSubscriptionList.privateTags(plaintext: "hello"))
        XCTAssertNil(PodcastSubscriptionList.privateTags(plaintext: #"{"url":"x"}"#))
    }

    func testPrivatePlaintextRoundTrips() {
        var list = PodcastSubscriptionList()
        list.otherPrivateTags = [["t", "keep"]]
        list.add(.feed("https://a.com/f"), shared: false)
        let text = try! XCTUnwrap(list.privatePlaintext)
        let back = PodcastSubscriptionList.read(tags: [], privateTags: PodcastSubscriptionList.privateTags(plaintext: text))
        XCTAssertEqual(back, list)
        XCTAssertNil(PodcastSubscriptionList().privatePlaintext)
    }

    // MARK: - Share my shows

    func testNewListIsPrivateByDefault() {
        let edit = PodcastSubscriptionList.edit(tags: [], privateTags: [], change: .add(.feed("https://a.com/f")),
                                                shareWhenEmpty: false)
        XCTAssertEqual(edit.list.publicTags, [])
        XCTAssertEqual(edit.list.privateItems, [.feed("https://a.com/f")])
        XCTAssertFalse(edit.shared)
        XCTAssertFalse(edit.keepContent)
    }

    func testEmptyListFollowsDeviceChoice() {
        let edit = PodcastSubscriptionList.edit(tags: [], privateTags: [], change: .add(.show(show)),
                                                shareWhenEmpty: true)
        XCTAssertEqual(edit.list.publicTags, [["p", show]])
        XCTAssertTrue(edit.keepContent)
    }

    func testAPublicListFromAnotherAppReadsAsShared() {
        let tags = [["url", "https://a.com/f"]]
        let list = PodcastSubscriptionList.read(tags: tags, privateTags: [])
        XCTAssertTrue(list.isShared(whenEmpty: false))
        // A new show joins the side the switch shows.
        let edit = PodcastSubscriptionList.edit(tags: tags, privateTags: [], change: .add(.feed("https://b.com/f")),
                                                shareWhenEmpty: false)
        XCTAssertEqual(edit.list.publicItems.count, 2)
    }

    func testSharingMovesEverythingAndBack() {
        let tags = [["alt", "x"], ["url", "https://a.com/f"]]
        let priv = [["url", "https://b.com/f"], ["t", "secret"]]
        let off = PodcastSubscriptionList.edit(tags: tags, privateTags: priv, change: .share(false), shareWhenEmpty: false)
        XCTAssertEqual(off.list.publicTags, [["alt", "x"]])
        XCTAssertEqual(off.list.privateItems, [.feed("https://a.com/f"), .feed("https://b.com/f")])
        XCTAssertEqual(off.list.otherPrivateTags, [["t", "secret"]], "unknown private tags stay private")
        XCTAssertFalse(off.shared)

        let on = PodcastSubscriptionList.edit(tags: off.list.publicTags,
                                              privateTags: off.list.privateTagList,
                                              change: .share(true), shareWhenEmpty: false)
        XCTAssertEqual(on.list.publicTags, [["alt", "x"], ["url", "https://a.com/f"], ["url", "https://b.com/f"]])
        XCTAssertEqual(on.list.privateTagList, [["t", "secret"]])
        XCTAssertTrue(on.shared)
    }

    func testRemoveFromEitherSideAndKeepContentWhenPrivateUnchanged() {
        let tags = [["url", "https://a.com/f"]]
        let priv = [["p", show]]
        let removePublic = PodcastSubscriptionList.edit(tags: tags, privateTags: priv,
                                                        change: .remove(.feed("https://a.com/f/")), shareWhenEmpty: false)
        XCTAssertEqual(removePublic.list.publicTags, [])
        XCTAssertTrue(removePublic.keepContent, "private part untouched: the old ciphertext goes back")

        let removePrivate = PodcastSubscriptionList.edit(tags: tags, privateTags: priv,
                                                         change: .remove(.show(show)), shareWhenEmpty: false)
        XCTAssertTrue(removePrivate.list.privateItems.isEmpty)
        XCTAssertFalse(removePrivate.keepContent)
        XCTAssertNil(removePrivate.list.privatePlaintext)
    }

    func testAddingWhatIsThereChangesNothing() {
        let priv = [["url", "https://a.com/f"]]
        let edit = PodcastSubscriptionList.edit(tags: [], privateTags: priv, change: .add(.feed("https://A.com/f")),
                                                shareWhenEmpty: true)
        XCTAssertTrue(edit.keepContent)
        XCTAssertEqual(edit.list.publicTags, [])
    }

    // MARK: - Episodes

    func testRSSEpisodeRef() {
        var feed = PodcastFeed(title: "Show", imageURL: "https://a.com/cover.jpg")
        let ep = PodcastEpisode(title: "One", guid: "g-1", enclosureURL: "https://a.com/1.mp3",
                                summary: "<p>Hi &amp;lt;there&amp;gt;</p><p>Two</p>")
        feed.episodes = [ep]
        let ref = try! XCTUnwrap(PodcastEpisodeRef(episode: ep, feed: feed, feedURL: "https://a.com/rss"))
        XCTAssertEqual(ref.playKey, "g-1")
        XCTAssertEqual(ref.playerID, "podcast:g-1")
        XCTAssertEqual(ref.artworkURL?.absoluteString, "https://a.com/cover.jpg")
        XCTAssertEqual(ref.summary, "Hi &lt;there&gt;\nTwo")
        XCTAssertEqual(ref.podcastID, .episode("g-1"))
        XCTAssertEqual(ref.show, .feed("https://a.com/rss"))

        var noGuid = ep
        noGuid.guid = nil
        XCTAssertEqual(PodcastEpisodeRef(episode: noGuid, feed: feed, feedURL: "x")?.playKey, "https://a.com/1.mp3")
        var blocked = ep
        blocked.isBlocked = true
        XCTAssertNil(PodcastEpisodeRef(episode: blocked, feed: feed, feedURL: "x"))
    }

    func testNostrShowBuilderAndEpisodeRef() {
        func ev(_ id: String, _ kind: Int, _ at: Int64, _ tags: [[String]], by: String? = nil) -> PodcastDiscoveryEvent {
            PodcastDiscoveryEvent(id: id, pubkey: by ?? show, createdAt: at, kind: kind, tags: tags, content: "")
        }
        let events = [
            ev("m1", 10154, 10, [["title", "Old"]]),
            ev("m2", 10154, 20, [["title", "Nostr Show"], ["image", "https://b.com/i.png"]]),
            ev("e1", 54, 30, [["title", "Ep 1"], ["audio", "https://b.com/1.mp3"],
                              ["i", "podcast:item:guid:shared-guid"]]),
            ev("p1", 30054, 40, [["d", "x"], ["title", "Old cut"], ["audio", "https://b.com/old.mp3"]]),
            ev("p2", 30054, 50, [["d", "x"], ["title", "New cut"], ["audio", "https://b.com/new.mp3"]]),
            ev("z", 54, 60, [["title", "Not theirs"], ["audio", "https://c.com/z.mp3"]],
               by: String(repeating: "cd", count: 32)),
        ]
        let s = PodcastNostrShowBuilder.show(pubkey: show, events: events)
        XCTAssertEqual(s.title, "Nostr Show")
        XCTAssertEqual(s.episodes.map(\.title), ["New cut", "Ep 1"])

        let ref1 = try! XCTUnwrap(PodcastEpisodeRef(nostr: s.episodes[1], show: s))
        XCTAssertEqual(ref1.playKey, "shared-guid", "an RSS twin with the same guid resumes in the same place")
        XCTAssertEqual(ref1.artworkURL?.absoluteString, "https://b.com/i.png")
        let ref0 = try! XCTUnwrap(PodcastEpisodeRef(nostr: s.episodes[0], show: s))
        XCTAssertEqual(ref0.playKey, "nostr:p2")
    }
}
