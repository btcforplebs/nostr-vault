import XCTest
@testable import MediaLogic

/// DM replies, the plain NIP-17 shape (DMReply): what we write and what we read.
final class DMReplyTests: XCTestCase {
    private let a = String(repeating: "a", count: 64)
    private let b = String(repeating: "b", count: 64)

    func testWritesOneETagWithEmptyHint() {
        XCTAssertEqual(DMReply.tags(parent: a), [["e", a, ""]])
        XCTAssertEqual(DMReply.tags(parent: nil), [])
        XCTAssertEqual(DMReply.tags(parent: "not-an-id"), [])
    }

    func testReadsOwnShapeAndOtherClients() {
        XCTAssertEqual(DMReply.parent(in: [["p", b], ["e", a, ""]], kind: 14), a)
        XCTAssertEqual(DMReply.parent(in: [["e", a]], kind: 15), a)
        XCTAssertEqual(DMReply.parent(in: [["e", a.uppercased(), "wss://r.example"]], kind: 14), a)
    }

    func testReplyMarkerWins() {
        XCTAssertEqual(DMReply.parent(in: [["e", a, "", "root"], ["e", b, "", "reply"]], kind: 14), b)
        XCTAssertEqual(DMReply.parent(in: [["e", a], ["e", b, "", "reply"]], kind: 14), b)
    }

    /// Agreed with Android: a root/mention/other-marked `e` is never the parent;
    /// without a "reply" marker, the first unmarked one is.
    func testFallbackSkipsMarkedTags() {
        XCTAssertEqual(DMReply.parent(in: [["e", a, "", "root"], ["e", b]], kind: 14), b)
        XCTAssertEqual(DMReply.parent(in: [["e", a, "", "mention"], ["e", b, "", ""]], kind: 14), b)
        XCTAssertNil(DMReply.parent(in: [["e", a, "", "root"]], kind: 14))
        XCTAssertNil(DMReply.parent(in: [["e", a, "", "weird"]], kind: 14))
    }

    func testIgnoresNonChatKindsAndBadIds() {
        XCTAssertNil(DMReply.parent(in: [["e", a]], kind: 7))
        XCTAssertNil(DMReply.parent(in: [["e", "abc"]], kind: 14))
        XCTAssertNil(DMReply.parent(in: [["p", a]], kind: 14))
    }

    /// The parent is kept on disk; chats saved before replies still load.
    func testMessageStoresReplyTo() throws {
        let m = DMMessage(id: "w", senderPubkey: b, content: "yes", timestamp: Date(timeIntervalSince1970: 1),
                          isFromMe: false, rumorId: b, replyTo: a)
        let back = try JSONDecoder().decode(DMMessage.self, from: JSONEncoder().encode(m))
        XCTAssertEqual(back.replyTo, a)
        let old = #"{"id":"w","senderPubkey":"\#(b)","content":"hi","timestamp":0,"isFromMe":false}"#
        XCTAssertNil(try JSONDecoder().decode(DMMessage.self, from: Data(old.utf8)).replyTo)
    }
}
