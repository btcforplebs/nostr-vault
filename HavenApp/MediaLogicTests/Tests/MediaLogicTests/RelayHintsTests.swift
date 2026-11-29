import XCTest
@testable import MediaLogic

final class RelayHintsTests: XCTestCase {
    private let alice = String(repeating: "a", count: 64)
    private let bob = String(repeating: "b", count: 64)
    private let carol = String(repeating: "c", count: 64)

    private var outboxes: [String: [String]] {
        [alice: ["ws://127.0.0.1:7777", "wss://192.168.1.4", "wss://alice.example/"],
         bob: ["wss://bob.example"]]
    }

    func testOutboxHintSkipsPrivateAndLoopback() {
        XCTAssertEqual(RelayHints.outboxHint(for: alice, outboxes: outboxes), "wss://alice.example")
        XCTAssertNil(RelayHints.outboxHint(for: carol, outboxes: outboxes))
    }

    func testNIP10ReplyHints() {
        let reply = NIP10Thread.replyTags(parentId: "p1", parentPubkey: bob,
                                          parentTags: [["e", "r", "", "root", alice], ["p", alice], ["p", carol]],
                                          parentKind: 1, relayHint: "wss://mine.example")
        let tags = RelayHints.apply(to: reply.tags, outboxes: outboxes)
        XCTAssertEqual(tags, [
            ["e", "r", "wss://alice.example", "root", alice],
            ["e", "p1", "wss://bob.example", "reply", bob],
            ["p", bob, "wss://bob.example"],
            ["p", alice, "wss://alice.example"],
            ["p", carol],
        ])
    }

    func testUnknownAuthorKeepsOldHint() {
        let tags = RelayHints.apply(to: [["e", "r", "wss://mine.example", "root"], ["e", "x", "wss://mine.example", "reply", carol]],
                                    outboxes: outboxes)
        XCTAssertEqual(tags, [["e", "r", "wss://mine.example", "root"], ["e", "x", "wss://mine.example", "reply", carol]])
    }

    func testNIP22CommentHints() {
        let tags = RelayHints.apply(to: [["E", "r", "", alice], ["K", "1111"], ["P", alice],
                                         ["e", "c1", "wss://mine.example", bob], ["k", "1111"], ["p", bob]],
                                    outboxes: outboxes)
        XCTAssertEqual(tags, [["E", "r", "wss://alice.example", alice], ["K", "1111"], ["P", alice, "wss://alice.example"],
                              ["e", "c1", "wss://bob.example", bob], ["k", "1111"], ["p", bob, "wss://bob.example"]])
    }
}
