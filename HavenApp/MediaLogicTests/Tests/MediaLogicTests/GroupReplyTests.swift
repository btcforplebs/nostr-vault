import XCTest
@testable import MediaLogic

/// Group chat fixes step 3: q-tag replies and several photos in one message.
final class GroupReplyTests: XCTestCase {
    private let parent = String(repeating: "a", count: 64)
    private let author = String(repeating: "b", count: 64)
    private let me = String(repeating: "c", count: 64)

    func testReplyTagsAreQAndP() {
        XCTAssertEqual(GroupReply.tags(parentId: parent, parentPubkey: author, relay: "wss://g.example", me: me),
                       [["q", parent, "wss://g.example", author], ["p", author]])
        // Replying to yourself tags nobody.
        XCTAssertEqual(GroupReply.tags(parentId: parent, parentPubkey: me, relay: "wss://g.example", me: me),
                       [["q", parent, "wss://g.example", me]])
    }

    func testParentFromQOrReplyMarkedE() {
        XCTAssertEqual(GroupReply.parentId([["h", "g"], ["q", parent, "", author]]), parent)
        XCTAssertEqual(GroupReply.parentId([["e", parent, "", "reply"]]), parent)
        XCTAssertNil(GroupReply.parentId([["e", parent, "", "root"]]))
        XCTAssertNil(GroupReply.parentId([["q", "30023:\(author):d"]]))
        XCTAssertNil(GroupReply.parentId([["h", "g"]]))
    }

    func testReceivedReplyKeepsItsParent() throws {
        let ref = try GroupRef.make(relay: "wss://g.example", groupId: "g").get()
        let event = GroupWireEvent(id: String(repeating: "1", count: 64), pubkey: author, createdAt: 1, kind: 9,
                                   tags: [["h", "g"], ["q", parent, "wss://g.example", me]], content: "yes")
        XCTAssertEqual(GroupMessage(event: event, ref: ref, me: me)?.replyTo, parent)
    }

    func testPreviewIsFirstLineOrMediaWord() {
        XCTAssertEqual(GroupReply.preview("hello\nsecond"), "hello")
        XCTAssertEqual(GroupReply.preview("https://x.example/a.jpg"), "Photo")
        XCTAssertEqual(GroupReply.preview("https://x.example/a.mp4"), "Video")
        XCTAssertEqual(GroupReply.preview(String(repeating: "x", count: 100), limit: 10), "xxxxxxxxxx…")
    }

    func testSeveralLinksEachOnTheirOwnLineAndSplitBack() {
        let links = ["https://x.example/a.jpg", "https://x.example/b.png", "https://x.example/c.mp4"].map { URL(string: $0)! }
        let content = GroupPhoto.content(text: " look ", links: links)
        XCTAssertEqual(content, "look\nhttps://x.example/a.jpg\nhttps://x.example/b.png\nhttps://x.example/c.mp4")
        let split = DMAttachment.split(content, withVideos: true)
        XCTAssertEqual(split.images.count, 2)
        XCTAssertEqual(split.videos.count, 1)
        XCTAssertEqual(split.text, "look")
        XCTAssertEqual(GroupPhoto.content(text: "", links: [links[0]]), links[0].absoluteString)
    }
}
