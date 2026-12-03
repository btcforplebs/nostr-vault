import XCTest
@testable import MediaLogic

/// Kind 7 reactions in DMs and groups: on the message their last `e` tag
/// names, each once, one per person per emoji, grouped into chips.
final class MessageReactionsTests: XCTestCase {
    private let msg = String(repeating: "a", count: 64)
    private let other = String(repeating: "b", count: 64)
    private func id(_ n: Int) -> String { String(format: "%064x", n) }

    private func rx(_ n: Int, by pubkey: String, _ content: String, on target: String? = nil,
                    tags extra: [[String]] = [], at t: Int64 = 100) -> MessageReaction? {
        MessageReaction(id: id(n), pubkey: pubkey, content: content,
                        tags: [["e", other], ["e", target ?? msg], ["p", "x"], ["k", "14"]] + extra, createdAt: t)
    }

    func testTargetIsTheLastETag() throws {
        XCTAssertEqual(try XCTUnwrap(rx(1, by: "p1", "🔥")).target, msg)
    }

    func testNoETagOrBadIdIsNoReaction() {
        XCTAssertNil(MessageReaction(id: id(1), pubkey: "p1", content: "+", tags: [["p", "x"]], createdAt: 1))
        XCTAssertNil(MessageReaction(id: "nothex", pubkey: "p1", content: "+", tags: [["e", msg]], createdAt: 1))
    }

    func testOnlyEmojiTagsAreKept() throws {
        let r = try XCTUnwrap(rx(1, by: "p1", ":cat:", tags: [["emoji", "cat", "https://e.example/cat.png"]]))
        XCTAssertEqual(r.tags, [["emoji", "cat", "https://e.example/cat.png"]])
    }

    func testSameReactionTwiceCountsOnce() throws {
        var set = MessageReactionSet()
        XCTAssertTrue(set.insert(try XCTUnwrap(rx(1, by: "p1", "🔥"))))
        XCTAssertFalse(set.insert(try XCTUnwrap(rx(1, by: "p1", "🔥"))), "same id")
        XCTAssertFalse(set.insert(try XCTUnwrap(rx(2, by: "p1", "🔥"))), "same person, same emoji")
        XCTAssertTrue(set.insert(try XCTUnwrap(rx(3, by: "p1", "😂"))))
        XCTAssertEqual(set.on(msg).count, 2)
    }

    func testChipsMostUsedFirstWithLikeAsHeart() throws {
        var set = MessageReactionSet()
        set.insert(try XCTUnwrap(rx(1, by: "p1", "😂", at: 1)))
        set.insert(try XCTUnwrap(rx(2, by: "p2", "+", at: 2)))
        set.insert(try XCTUnwrap(rx(3, by: "p3", "+", at: 3)))
        set.insert(try XCTUnwrap(rx(4, by: "p4", "🔥", on: other, at: 4)))
        let chips = set.chips(on: msg)
        XCTAssertEqual(chips.map(\.emoji), ["❤️", "😂"])
        XCTAssertEqual(chips.first?.reactorPubkeys, ["p2", "p3"])
        XCTAssertEqual(set.chips(on: other).map(\.emoji), ["🔥"])
    }

    func testCapDropsTheOldest() throws {
        var set = MessageReactionSet()
        for n in 0...MessageReactionSet.cap {
            set.insert(try XCTUnwrap(rx(n + 1, by: "p\(n)", "🔥", at: Int64(n))))
        }
        XCTAssertEqual(set.count, MessageReactionSet.cap)
        XCTAssertFalse(set.on(msg).contains { $0.id == id(1) })
    }

    func testConversationKeepsReactionWrapIds() throws {
        var set = MessageReactionSet()
        var r = try XCTUnwrap(rx(1, by: "p1", "🔥"))
        r.wrapId = "wrap1"
        set.insert(r)
        let conversation = DMConversation(id: "c", messages: [], unreadCount: 0, reactions: set)
        XCTAssertEqual(conversation.reactionWrapIds, ["wrap1"])
        let back = try JSONDecoder().decode(DMConversation.self, from: JSONEncoder().encode(conversation))
        XCTAssertEqual(back.reactions, set)
        // A conversation saved before reactions still reads.
        let old = try JSONDecoder().decode(DMConversation.self, from: Data(#"{"id":"c","messages":[],"unreadCount":0}"#.utf8))
        XCTAssertNil(old.reactions)
    }

    // MARK: taking back (kind 5)

    func testAuthorsDeleteRemovesAndBlocksItComingBack() throws {
        var set = MessageReactionSet()
        var r = try XCTUnwrap(rx(1, by: "p1", "🔥"))
        r.wrapId = "w1"
        set.insert(r)
        XCTAssertTrue(set.delete([id(1)], by: "p1", wrapId: "w2", at: 200))
        XCTAssertTrue(set.on(msg).isEmpty)
        XCTAssertFalse(set.insert(r), "read again from its wrap, it stays gone")
        XCTAssertEqual(Set(set.wrapIds), ["w1", "w2"], "both wraps stay known so a launch skips them")
    }

    func testDeleteBeforeTheReactionStillWins() throws {
        var set = MessageReactionSet()
        XCTAssertFalse(set.delete([id(1)], by: "p1", at: 200))
        XCTAssertFalse(set.insert(try XCTUnwrap(rx(1, by: "p1", "🔥"))))
        XCTAssertTrue(set.on(msg).isEmpty)
    }

    func testSomeoneElsesDeleteDoesNothing() throws {
        var set = MessageReactionSet()
        set.insert(try XCTUnwrap(rx(1, by: "p1", "🔥")))
        XCTAssertFalse(set.delete([id(1)], by: "p2", at: 200))
        XCTAssertEqual(set.on(msg).count, 1)
        XCTAssertEqual(set.mine(on: msg, me: "p1").map(\.id), [id(1)])
        XCTAssertTrue(set.mine(on: msg, me: "p2").isEmpty)
    }

    func testReactAgainAfterRemoving() throws {
        var set = MessageReactionSet()
        set.insert(try XCTUnwrap(rx(1, by: "p1", "🔥")))
        set.delete([id(1)], by: "p1", at: 200)
        XCTAssertTrue(set.insert(try XCTUnwrap(rx(2, by: "p1", "🔥"))))
        XCTAssertEqual(set.chips(on: msg).map(\.emoji), ["🔥"])
    }

    func testSetSavedBeforeTombstonesStillReads() throws {
        let set = try JSONDecoder().decode(MessageReactionSet.self, from: Data(#"{"byTarget":{}}"#.utf8))
        XCTAssertEqual(set.count, 0)
    }

    func testGroupReactionTags() {
        let ref = GroupRef(relayURL: "wss://g.example", groupId: "g1")
        XCTAssertEqual(GroupFrames.reactionTags(ref, messageId: msg, author: "au", emojiTag: nil, content: "🔥"),
                       [["h", "g1"], ["e", msg], ["p", "au"], ["k", "9"]])
        XCTAssertEqual(GroupFrames.reactionDeleteTags(ref, reactionId: id(1)), [["h", "g1"], ["e", id(1)], ["k", "7"]])
        XCTAssertEqual(GroupFrames.reactionFilter(ref)["kinds"] as? [Int], [7, 5, 9005])
    }
}
