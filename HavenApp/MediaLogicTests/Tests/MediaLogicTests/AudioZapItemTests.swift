import XCTest
@testable import MediaLogic

/// Audio plan B8: zaps name the song (`a`) or podcast item (NIP-73 `i`/`k`).
/// Pure tag rules only: nothing here signs, posts or pays.
final class AudioZapItemTests: XCTestCase {
    private let artist = String(repeating: "a", count: 64)
    private lazy var address = "36787:\(artist):song-1"
    private let episodeGUID = "https://show.example/ep/1/"

    private func build(noteId: String = "", addressTag: String? = nil, item: AudioZapItem? = nil,
                       lnurl: String = "artist@example.com") -> [[String]] {
        ZapRequestTags.build(recipient: artist, relays: ["wss://r.example"], amountMsat: 21_000,
                             noteId: noteId, addressTag: addressTag, addressRelay: "wss://stream.example",
                             itemTags: item?.tags ?? [], lnurl: lnurl)
    }

    func testTrackZapAddsATag() {
        let item = AudioZapItem(target: AudioCommentTarget(trackAddress: address))
        XCTAssertEqual(item.tags, [["a", address]])
        XCTAssertEqual(build(item: item), [
            ["p", artist], ["relays", "wss://r.example"], ["amount", "21000"],
            ["a", address], ["lnurl", "artist@example.com"],
        ])
    }

    func testEpisodeZapAddsNip73IAndK() {
        let item = AudioZapItem(target: .podcast(.episode(episodeGUID), hint: "https://show.example/ep/1"))
        let tags = build(item: item)
        XCTAssertTrue(tags.contains(["i", "podcast:item:guid:" + episodeGUID, "https://show.example/ep/1"]))
        XCTAssertTrue(tags.contains(["k", "podcast:item:guid"]))
        XCTAssertFalse(tags.contains { $0.first == "a" || $0.first == "e" })
        XCTAssertEqual(tags.last, ["lnurl", "artist@example.com"])
    }

    func testShowZapUsesShowID() {
        let item = AudioZapItem(target: .podcast(.show("feed-guid"), hint: nil))
        XCTAssertEqual(item.tags, [["i", "podcast:guid:feed-guid"], ["k", "podcast:guid"]])
    }

    func testCommentZapNamesCommentAndItem() {
        let item = AudioZapItem(target: .podcast(.episode(episodeGUID), hint: nil), commentId: "c0ffee")
        let tags = build(noteId: item.commentId ?? "", item: item)
        XCTAssertEqual(tags[3], ["e", "c0ffee"])
        XCTAssertTrue(tags.contains(["i", "podcast:item:guid:" + episodeGUID]))
        // The comment, not the episode, is what a second tap repeats.
        XCTAssertNil(item.pendingItem(paying: artist))
        XCTAssertEqual(ZapPendingGuard.key(noteId: "c0ffee", address: item.pendingItem(paying: artist), pubkey: artist), "e:c0ffee")
    }

    func testWavlakeSongZapHasNoItemTags() {
        XCTAssertEqual(AudioZapItem().tags, [])
        XCTAssertEqual(build(item: AudioZapItem()), build())
    }

    /// The refactor out of ZapService keeps every existing caller's request byte for byte.
    func testExistingZapShapesUnchanged() {
        XCTAssertEqual(build(noteId: "n1", lnurl: "lnurl:LNURL1ABC"), [
            ["p", artist], ["relays", "wss://r.example"], ["amount", "21000"], ["e", "n1"], ["lnurl", "LNURL1ABC"],
        ])
        XCTAssertEqual(build(addressTag: "30311:\(artist):live"), [
            ["p", artist], ["relays", "wss://r.example"], ["amount", "21000"],
            ["a", "30311:\(artist):live", "wss://stream.example"], ["lnurl", "artist@example.com"],
        ])
    }

    func testItemATagNeverDoublesStreamA() {
        let item = AudioZapItem(target: .track(address: address))
        let tags = build(addressTag: address, item: item)
        XCTAssertEqual(tags.filter { $0.first == "a" }.count, 1)
    }

    func testPendingKeysDifferPerItem() {
        let a = AudioZapItem(target: .podcast(.episode("one"), hint: nil)).pendingItem(paying: artist)
        let b = AudioZapItem(target: .podcast(.episode("two"), hint: nil)).pendingItem(paying: artist)
        XCTAssertNotEqual(ZapPendingGuard.key(noteId: "", address: a, pubkey: artist),
                          ZapPendingGuard.key(noteId: "", address: b, pubkey: artist))
        XCTAssertEqual(ZapPendingGuard.key(noteId: "", address: AudioZapItem().pendingItem(paying: artist), pubkey: artist), "p:\(artist)")
    }

    func testPodcasterHexFromFeedNpub() throws {
        let data = try XCTUnwrap(Bech32.hexToData(artist))
        let npub = try XCTUnwrap(Bech32.encode(hrp: "npub", data: data))
        XCTAssertEqual(AudioZapRecipient.podcasterHex(npub: npub), artist)
        // A broken checksum, a different kind of key or nothing pays no one.
        var broken = npub
        broken.removeLast()
        broken.append(npub.last == "q" ? "p" : "q")
        XCTAssertNil(AudioZapRecipient.podcasterHex(npub: broken))
        XCTAssertNil(AudioZapRecipient.podcasterHex(npub: Bech32.encode(hrp: "nsec", data: data)))
        XCTAssertNil(AudioZapRecipient.podcasterHex(npub: nil))
    }
}
