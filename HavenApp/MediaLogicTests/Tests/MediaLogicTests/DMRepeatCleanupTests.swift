import XCTest
@testable import MediaLogic

/// Copies of one message that older builds saved go; the message, and
/// everything that only looks like a copy, stays.
final class DMRepeatCleanupTests: XCTestCase {
    private let ra = String(repeating: "a", count: 64), rb = String(repeating: "b", count: 64), rc = String(repeating: "c", count: 64)

    private func msg(_ wrap: String, _ rumor: String?, at t: Double = 100, _ text: String = "ok", mine: Bool = false,
                     nip04: Bool = false, state: DMSendState? = nil) -> DMMessage {
        DMMessage(id: wrap, senderPubkey: mine ? "me" : "s", content: text, timestamp: Date(timeIntervalSince1970: t),
                  isFromMe: mine, isNIP04: nip04, sendState: state, rumorId: rumor)
    }

    private func clean(_ messages: [DMMessage], unread: Int = 0) -> (ids: [String], unread: Int, removed: Set<String>) {
        var list = [DMConversation(id: "p", messages: messages, unreadCount: unread)]
        let removed = DMRepeatCleanup.run(&list)
        return (list[0].messages.map(\.id), list[0].unreadCount, removed)
    }

    func testOneCopyStaysTheFirst() {
        let r = clean([msg("1", ra), msg("2", ra), msg("3", rb, at: 200), msg("4", ra, at: 100)])
        XCTAssertEqual(r.ids, ["1", "3"])
        XCTAssertEqual(r.removed, ["2", "4"])
    }

    func testASecondRunFindsNothing() {
        var list = [DMConversation(id: "p", messages: [msg("1", ra), msg("2", ra)], unreadCount: 2)]
        XCTAssertEqual(DMRepeatCleanup.run(&list), ["2"])
        XCTAssertEqual(DMRepeatCleanup.run(&list), [])
        XCTAssertEqual(list[0].unreadCount, 1)
    }

    /// The first copy was saved by a build that kept neither yet (Tron, #4412).
    func testTheKeptCopyTakesOverAReplyLinkAndEmojiOnlyALaterOneHas() {
        let fire = [CustomEmoji(shortcode: "fire", url: "https://e.example/f.png")]
        var reply = msg("2", ra), both = msg("3", ra), kept = msg("1", ra)
        reply.replyTo = rb
        both.replyTo = rc
        both.emoji = fire
        var list = [DMConversation(id: "p", messages: [kept, reply, both], unreadCount: 0)]
        XCTAssertEqual(DMRepeatCleanup.run(&list), ["2", "3"])
        XCTAssertEqual(list[0].messages.map(\.id), ["1"])
        XCTAssertEqual(list[0].messages[0].replyTo, rb)
        XCTAssertEqual(list[0].messages[0].emoji, fire)
        // What it has itself stays, and a message that isn't the same gives nothing.
        kept.replyTo = rb
        var other = msg("4", ra, "other")
        other.emoji = fire
        list = [DMConversation(id: "p", messages: [kept, both, other], unreadCount: 0)]
        _ = DMRepeatCleanup.run(&list)
        XCTAssertEqual(list[0].messages.map(\.id), ["1", "4"])
        XCTAssertEqual(list[0].messages[0].replyTo, rb)
        list = [DMConversation(id: "p", messages: [msg("1", ra), other], unreadCount: 0)]
        _ = DMRepeatCleanup.run(&list)
        XCTAssertNil(list[0].messages[0].emoji)
    }

    // MARK: Left alone

    func testWithoutACertainIdNothingGoes() {
        XCTAssertEqual(clean([msg("1", nil), msg("2", nil)]).ids, ["1", "2"])
        XCTAssertEqual(clean([msg("1", "short"), msg("2", "short")]).ids, ["1", "2"])
        XCTAssertEqual(clean([msg("1", ra, nip04: true), msg("2", ra, nip04: true)]).ids, ["1", "2"])
    }

    func testTheSameWordsAreNotTheSameMessage() {
        XCTAssertEqual(clean([msg("1", ra), msg("2", rb)]).ids, ["1", "2"])
    }

    func testAFileThatDisagreesWithTheIdIsNotTrusted() {
        XCTAssertEqual(clean([msg("1", ra, "ok"), msg("2", ra, "other")]).ids, ["1", "2"])
        XCTAssertEqual(clean([msg("1", ra, at: 1), msg("2", ra, at: 2)]).ids, ["1", "2"])
    }

    func testYourOwnNotSentMessagesStay() {
        XCTAssertEqual(clean([msg("1", ra, mine: true), msg("2", ra, mine: true, state: .failed),
                              msg("3", ra, mine: true, state: .sending)]).ids, ["1", "2", "3"])
    }

    func testTheSameMessageInAnotherChatStays() {
        var list = [DMConversation(id: "p", messages: [msg("1", ra)], unreadCount: 1),
                    DMConversation(id: "q", messages: [msg("2", ra)], unreadCount: 1)]
        XCTAssertEqual(DMRepeatCleanup.run(&list), [])
        XCTAssertEqual(list.map(\.messages.count), [1, 1])
    }

    // MARK: Unread and reactions

    func testUnreadCountsMessagesNotCopies() {
        // Three messages, thirteen wraps each, none read.
        let all = [ra, rb, rc].enumerated().flatMap { n, r -> [DMMessage] in (0..<13).map { msg("\(n)-\($0)", r, at: Double(n)) } }
        XCTAssertEqual(clean(all, unread: 39).unread, 3)
        // Read, then sent again three times.
        XCTAssertEqual(clean((0..<4).map { msg("\($0)", ra) }, unread: 3).unread, 0)
        // Copies read long ago; one new message since.
        XCTAssertEqual(clean((0..<4).map { msg("\($0)", ra) } + [msg("n", rb, at: 200)], unread: 1).unread, 1)
        XCTAssertEqual(clean([msg("1", ra), msg("2", ra), msg("m", rb, at: 300, mine: true)], unread: 0).unread, 0)
    }

    func testReactionsStay() throws {
        var set = MessageReactionSet()
        set.insert(try XCTUnwrap(MessageReaction(id: rc, pubkey: rb, content: "🔥", tags: [["e", ra]], createdAt: 1, wrapId: "w")))
        var list = [DMConversation(id: "p", messages: [msg("1", ra), msg("2", ra)], unreadCount: 0, reactions: set)]
        _ = DMRepeatCleanup.run(&list)
        XCTAssertEqual(list[0].reactions?.on(ra).count, 1)
        XCTAssertEqual(list[0].reactionWrapIds, ["w"])
    }

    // MARK: Nothing lost, nothing back

    func testARemovedCopyFromARelayIsStillARepeat() {
        var list = [DMConversation(id: "p", messages: [msg("1", ra), msg("2", ra)], unreadCount: 0)]
        _ = DMRepeatCleanup.run(&list)
        XCTAssertTrue(DMRepeat.isRepeat(msg("2", ra), in: list[0].messages), "even if its wrap id were forgotten")
    }

    /// The app dies, or the disk is full, before the cleaned chats are saved.
    func testAFailedSaveKeepsTheOldFileWhole() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dm_cache_\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let before = [DMConversation(id: "p", messages: [msg("1", ra), msg("2", ra), msg("3", rb, at: 200)], unreadCount: 3)]
        try DMCacheFile.encode(before).write(to: url)
        var list = try XCTUnwrap(DMCacheFile.decode(Data(contentsOf: url)))
        _ = DMRepeatCleanup.run(&list)
        let cleaned = list
        struct Full: Error {}
        let writer = DMCacheWriter(delay: 60) { _, _ in throw Full() }
        writer.schedule(url) { try DMCacheFile.encode(cleaned) }
        writer.flushAndWait()
        var again = try XCTUnwrap(DMCacheFile.decode(Data(contentsOf: url)))
        XCTAssertEqual(again[0].messages.map(\.id), ["1", "2", "3"])
        XCTAssertEqual(DMRepeatCleanup.run(&again), ["2"], "the next launch does it again")
        XCTAssertEqual(again[0].messages.map(\.id), ["1", "3"])
    }

    func testRandomChatsKeepEveryMessageOnce() {
        for _ in 0..<300 {
            let messages = (0..<40).map { i -> DMMessage in
                let n = Int.random(in: 0..<12)
                let id: String? = n == 0 ? nil : String(repeating: String(format: "%02x", n), count: 32)
                return msg("w\(i)", id, at: Double(n), "m\(n)")
            }
            let unread = Int.random(in: 0...40), r = clean(messages, unread: unread)
            let left = messages.filter { r.ids.contains($0.id) }
            XCTAssertEqual(Set(left.compactMap(\.rumorId)), Set(messages.compactMap(\.rumorId)))
            XCTAssertEqual(left.compactMap(\.rumorId).count, Set(messages.compactMap(\.rumorId)).count)
            XCTAssertEqual(left.filter { $0.rumorId == nil }.count, messages.filter { $0.rumorId == nil }.count)
            XCTAssertEqual(r.removed, Set(messages.map(\.id)).subtracting(r.ids))
            XCTAssertLessThanOrEqual(r.unread, min(unread, r.ids.count))
        }
    }
}
