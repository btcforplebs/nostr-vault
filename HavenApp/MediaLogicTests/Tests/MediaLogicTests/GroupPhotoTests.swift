import XCTest
@testable import MediaLogic

/// A group photo: the link on its own line after the words, and an imeta tag.
final class GroupPhotoTests: XCTestCase {
    private let url = URL(string: "https://blossom.example/abc.jpg")!

    func testContentIsWordsThenLinkAndSplitsBack() {
        let content = GroupPhoto.content(text: " look ", url: url)
        XCTAssertEqual(content, "look\nhttps://blossom.example/abc.jpg")
        let split = DMAttachment.split(content)
        XCTAssertEqual(split.text, "look")
        XCTAssertEqual(split.images, [url])
        XCTAssertEqual(GroupPhoto.content(text: "", url: url), url.absoluteString)
    }

    func testImetaFields() {
        XCTAssertEqual(GroupPhoto.imeta(url: url, mime: "image/jpeg", sha256: "ab", byteCount: 10, width: 4, height: 3),
                       ["imeta", "url https://blossom.example/abc.jpg", "m image/jpeg", "x ab", "size 10", "dim 4x3"])
        XCTAssertEqual(GroupPhoto.imeta(url: url, mime: "image/gif", sha256: "ab", byteCount: 0, width: nil, height: nil),
                       ["imeta", "url https://blossom.example/abc.jpg", "m image/gif", "x ab"])
    }
}

/// Step 1 of the group chat fixes (2026-12-06).
final class GroupPhotoLinkTests: XCTestCase {
    func testExtensionlessBlossomLinkGetsTheMimeExtension() {
        let bare = URL(string: "https://blossom.example/abcdef")!
        XCTAssertEqual(GroupPhoto.link(bare, mime: "image/jpeg").absoluteString, "https://blossom.example/abcdef.jpg")
        XCTAssertEqual(GroupPhoto.link(bare, mime: "image/png").absoluteString, "https://blossom.example/abcdef.png")
        // The link with its extension is a photo to the bubble; the bare one is not.
        XCTAssertEqual(DMAttachment.split(GroupPhoto.link(bare, mime: "image/jpeg").absoluteString).images.count, 1)
        XCTAssertEqual(DMAttachment.split(bare.absoluteString).images.count, 0)
    }

    func testLinkWithAnExtensionIsKept() {
        let url = URL(string: "https://blossom.example/abc.jpg")!
        XCTAssertEqual(GroupPhoto.link(url, mime: "image/png"), url)
    }

    func testProfilesWantedAreSenderAndMentions() throws {
        let a = String(repeating: "a", count: 64), b = String(repeating: "b", count: 64)
        let tag = try XCTUnwrap(ChatMentionQuery.nprofile(b, relay: nil))
        let ref = try GroupRef.make(relay: "wss://relay.example", groupId: "g").get()
        func message(_ text: String, me: String) throws -> GroupMessage {
            let event = GroupWireEvent(id: String(repeating: "1", count: 64), pubkey: a, createdAt: 1, kind: 9,
                                       tags: [["h", "g"]], content: text)
            return try XCTUnwrap(GroupMessage(event: event, ref: ref, me: me))
        }
        XCTAssertEqual(GroupChatProfiles.wanted(try message("hi nostr:\(tag) and nostr:\(tag)", me: b)), [a, b])
        XCTAssertEqual(GroupChatProfiles.wanted(try message("hi", me: a)), [])
    }
}
