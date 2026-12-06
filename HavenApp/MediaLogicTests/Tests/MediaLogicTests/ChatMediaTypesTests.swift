import XCTest
@testable import MediaLogic

/// Group chat fixes step 2: imeta and bare Blossom links make photos and videos inline.
final class ChatMediaTypesTests: XCTestCase {
    private let blobHash = "996c5895c5578d856e32a55753e3a186b7b88076edc9845891e317aacc0b610d"
    private var bare: String { "https://logen.btcforplebs.com/\(blobHash)" }

    func testImetaReadsUrlAndMime() {
        let tags = [["h", "g"], ["imeta", "url https://x.example/a", "m image/JPEG", "dim 1x1"], ["imeta", "url https://x.example/b"]]
        XCTAssertEqual(ChatMediaTypes.imeta(tags), ["https://x.example/a": "image/jpeg"])
    }

    func testBareBlobLink() {
        XCTAssertTrue(ChatMediaTypes.isBareBlobLink(URL(string: bare)!))
        XCTAssertFalse(ChatMediaTypes.isBareBlobLink(URL(string: bare + ".mp4")!))
        XCTAssertFalse(ChatMediaTypes.isBareBlobLink(URL(string: "https://x.example/abc")!))
        XCTAssertEqual(ChatMediaTypes.unknownBlobLinks(in: "look\n\n\(bare)", known: [:]).map(\.absoluteString), [bare])
        XCTAssertEqual(ChatMediaTypes.unknownBlobLinks(in: bare, known: [bare: "video/mp4"]), [])
    }

    /// Logen's "Working on this new feature…" message in NV GANG: no extension, no imeta, served as video/mp4.
    func testBareVideoLinkWithItsTypeIsAVideo() {
        let text = "Working on this new feature for the post button this morning\n\n\(bare)"
        let without = DMAttachment.split(text, withVideos: true)
        XCTAssertEqual(without.videos, [])
        let with = DMAttachment.split(text, withVideos: true, types: [bare: "video/mp4"])
        XCTAssertEqual(with.videos.map(\.absoluteString), [bare + ".mp4"])
        XCTAssertEqual(with.text, "Working on this new feature for the post button this morning")
    }

    func testImetaImageWithoutExtensionIsAPhoto() {
        let url = "https://cdn.example/media/abc"
        let split = DMAttachment.split("hi \(url)", types: [url: "image/png"])
        XCTAssertEqual(split.images.map(\.absoluteString), [url])
        XCTAssertEqual(split.text, "hi")
    }

    func testTypedVideoStaysTextWithoutWithVideos() {
        let split = DMAttachment.split(bare, types: [bare: "video/mp4"])
        XCTAssertEqual(split.videos, [])
        XCTAssertEqual(split.text, bare)
    }

    func testMp4AndJpgFromTheGroup() {
        let jpg = "https://logen.btcforplebs.com/c02a82dcf055de1543007434377b018545ddc2434ac75c631526d7c45d97c125.jpg"
        XCTAssertEqual(DMAttachment.split(jpg, withVideos: true).images.count, 1)
        XCTAssertEqual(DMAttachment.split(bare + ".mp4", withVideos: true).videos.count, 1)
    }

    func testLinkInBracketsOrBeforePunctuation() {
        XCTAssertEqual(DMAttachment.split("see (https://x.example/a.jpg).").images.map(\.absoluteString), ["https://x.example/a.jpg"])
        XCTAssertEqual(DMAttachment.split("<https://x.example/a.png>,").images.count, 1)
    }
}

final class ChatMentionTokensTests: XCTestCase {
    private let alice = String(repeating: "ab", count: 32)
    private let alice2 = String(repeating: "cd", count: 32)
    private let al = String(repeating: "ef", count: 32)

    func testPickShowsNameAndSendWritesNprofile() throws {
        var tokens = ChatMentionTokens()
        let label = tokens.label(name: "Alice", pubkey: alice)
        XCTAssertEqual(label, "@Alice")
        let token = try XCTUnwrap(ChatMentionQuery.token(old: "yo @Al", new: "yo @Ali"))
        let text = try XCTUnwrap(ChatMentionQuery.insert(token, label: label, into: "yo @Ali"))
        XCTAssertEqual(text, "yo @Alice ")
        let out = tokens.resolve(text + "hi", relay: "wss://g.example")
        let profile = try XCTUnwrap(ChatMentionQuery.nprofile(alice, relay: "wss://g.example"))
        XCTAssertEqual(out.content, "yo nostr:\(profile) hi")
        XCTAssertEqual(out.pubkeys, [alice])
        XCTAssertEqual(MessageMentions.mentions(in: out.content).map(\.pubkey), [alice])
    }

    func testSameNameGetsASuffixAndLongestWins() {
        var tokens = ChatMentionTokens()
        XCTAssertEqual(tokens.label(name: "Alice", pubkey: alice), "@Alice")
        XCTAssertEqual(tokens.label(name: "Alice", pubkey: alice2), "@Alice·cdcdcdcd")
        XCTAssertEqual(tokens.label(name: "Al", pubkey: al), "@Al")
        let out = tokens.resolve("@Alice·cdcdcdcd and @Alice and @Al", relay: nil)
        XCTAssertEqual(out.pubkeys, [alice2, alice, al])
        XCTAssertFalse(out.content.contains("@"))
    }

    func testEditedLabelStaysText() {
        var tokens = ChatMentionTokens()
        _ = tokens.label(name: "Alice", pubkey: alice)
        XCTAssertEqual(tokens.resolve("@Alic is here, bob@Alice too", relay: nil).content, "@Alic is here, bob@Alice too")
        XCTAssertEqual(tokens.resolve("@Alicex", relay: nil).pubkeys, [])
    }
}
