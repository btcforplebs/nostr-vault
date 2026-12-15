import XCTest
@testable import MediaLogic

/// What a Vault-list line shows besides its words (Logen 2026-12-15): videos
/// and YouTube links as thumbnails, GIFs, imeta-only media, one link card.
final class VaultActivityMediaTests: XCTestCase {
    private let me = String(repeating: "a", count: 64)
    private let ann = String(repeating: "b", count: 64)
    private let blob = String(repeating: "e", count: 64)

    private func note(_ id: String, _ pubkey: String, kind: Int = 1, content: String,
                      tags: [[String]] = []) -> VaultActivity.Event {
        VaultActivity.Event(note: NostrEvent(id: id, pubkey: pubkey, created_at: 100, kind: kind,
                                             tags: tags, content: content, sig: ""))
    }

    func testVideosAndEveryYouTubeShapeBecomeThumbnailsAndLeaveTheWords() {
        let content = """
        clip https://v.example/a.mp4?t=3 and https://youtu.be/dQw4w9WgXcQ \
        https://m.youtube.com/watch?v=dQw4w9WgXcQ https://www.youtube.com/shorts/abcdefghijk end
        """
        let event = note("n", ann, content: content)
        XCTAssertEqual(event.images.map(\.absoluteString), [
            "https://v.example/a.mp4?t=3", "https://youtu.be/dQw4w9WgXcQ",
            "https://m.youtube.com/watch?v=dQw4w9WgXcQ", "https://www.youtube.com/shorts/abcdefghijk",
        ])
        XCTAssertNil(event.link)
        XCTAssertEqual(VaultActivity.preview(of: event), "clip and end")
        XCTAssertTrue(event.images.allSatisfy { VaultActivity.isPlayable($0, tags: []) })
    }

    func testAPictureFollowedByACommaShowsOnceAndLeavesTheWords() {
        let event = note("n", ann, content: "look https://img.example/a.gif?x=1, and https://img.example/b.jpg.")
        XCTAssertEqual(event.images.map(\.absoluteString), ["https://img.example/a.gif?x=1", "https://img.example/b.jpg"])
        XCTAssertEqual(VaultActivity.preview(of: event), "look , and .")
        XCTAssertFalse(event.images.contains { VaultActivity.isPlayable($0, tags: []) })
    }

    func testImetaOnlyMediaIsShownAndAnImetaVideoIsPlayable() {
        let url = "https://blossom.example/\(blob)"
        let tags = [["imeta", "url \(url)", "m video/mp4"], ["p", me]]
        let event = note("n", ann, content: "no link in the words", tags: tags)
        XCTAssertEqual(event.images.map(\.absoluteString), [url])
        XCTAssertTrue(VaultActivity.isPlayable(event.images[0], tags: tags))
        XCTAssertFalse(VaultActivity.isPlayable(event.images[0], tags: [["imeta", "url \(url)", "m image/png"]]))
        XCTAssertEqual(VaultActivity.preview(of: event), "no link in the words")
    }

    func testTheFirstOtherLinkGetsTheCardAndLeavesTheWords() {
        let event = note("n", ann, content: "see https://youtu.be/dQw4w9WgXcQ then https://a.example/post, and https://b.example/x")
        XCTAssertEqual(event.link?.absoluteString, "https://a.example/post")
        XCTAssertEqual(VaultActivity.preview(of: event), "see then , and https://b.example/x")
    }

    func testAudioStaysInTheWords() {
        let event = note("n", ann, content: "song https://a.example/s.mp3")
        XCTAssertEqual(event.images, [])
        XCTAssertEqual(VaultActivity.preview(of: event), "song https://a.example/s.mp3")
    }

    func testLikesAndZapsCarryTheirTargetsMediaNotTheirOwn() {
        let reaction = note("r", ann, kind: 7, content: "https://img.example/emoji.gif")
        XCTAssertEqual(reaction.images, [])
        XCTAssertNil(reaction.link)
        let lines = VaultActivity.build(
            events: [
                note("post", me, content: "mine https://v.example/a.mov https://site.example/page"),
                note("r1", ann, kind: 7, content: "+", tags: [["e", "post"], ["p", me]]),
            ],
            owner: me, noteKinds: [1], now: 200)
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines[0].images.map(\.absoluteString), ["https://v.example/a.mov"])
        XCTAssertEqual(lines[0].link?.absoluteString, "https://site.example/page")
        XCTAssertEqual(lines[0].preview, "mine")
    }

    func testAReplyLineCarriesItsLink() {
        let lines = VaultActivity.build(
            events: [note("reply", ann, content: "hi https://site.example/x", tags: [["e", "post"], ["p", me]])],
            owner: me, noteKinds: [1], now: 200)
        XCTAssertEqual(lines.first?.link?.absoluteString, "https://site.example/x")
        XCTAssertEqual(lines.first?.preview, "hi")
    }
}
