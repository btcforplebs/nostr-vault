import XCTest
@testable import MediaLogic

/// A failed chat send keeps the failed words and what was typed since.
final class ChatFailedWordsTests: XCTestCase {
    private let al = String(repeating: "a", count: 64)
    private let bo = String(repeating: "b", count: 64)

    private func words(_ typed: String, _ mentions: ChatMentionTokens = ChatMentionTokens()) -> ChatFailedWords {
        ChatFailedWords(typed: typed, mentions: mentions, resolved: mentions.resolve(typed, relay: nil).content)
    }

    func testBothTheFailedWordsAndTheNewOnesStay() {
        let back = words("first message").back(into: "second one", mentions: ChatMentionTokens())
        XCTAssertEqual(back.text, "first message\nsecond one")
    }

    func testAnEmptyBoxGetsJustTheFailedWords() {
        XCTAssertEqual(words("hello").back(into: " \n", mentions: ChatMentionTokens()).text, "hello")
        XCTAssertEqual(words("").back(into: "typed since", mentions: ChatMentionTokens()).text, "typed since")
    }

    func testNamesComeBackAsTypedAndStillMeanTheSamePeople() {
        var failed = ChatMentionTokens(), now = ChatMentionTokens()
        let a = failed.label(name: "Al", pubkey: al), b = now.label(name: "Bo", pubkey: bo)
        let back = words("hi \(a)", failed).back(into: "and \(b)", mentions: now)
        XCTAssertEqual(back.text, "hi @Al\nand @Bo")
        XCTAssertEqual(back.mentions.resolve(back.text, relay: nil).pubkeys, [al, bo])
    }

    func testANameThatNowMeansSomeoneElseIsNeverSwapped() {
        var failed = ChatMentionTokens(), now = ChatMentionTokens()
        let a = failed.label(name: "Al", pubkey: al), b = now.label(name: "Al", pubkey: bo)
        XCTAssertEqual(a, b)
        let back = words("hi \(a)", failed).back(into: "and \(b)", mentions: now)
        XCTAssertTrue(back.text.hasPrefix("hi nostr:nprofile1"), back.text)
        XCTAssertEqual(back.mentions.resolve(back.text, relay: nil).pubkeys, [bo])
    }

    // MARK: - Held while the chat is closed

    func testHeldWordsWaitForTheirOwnAccountAndChatOnce() {
        var held = ChatHeldSends<Int>()
        held.hold(words: words("one"), account: "AA", chat: "x")
        held.hold(words: words("two"), items: [7], account: "aa", chat: "x")
        XCTAssertNil(held.take(account: "bb", chat: "x"), "never another account's")
        XCTAssertNil(held.take(account: "aa", chat: "y"), "never another chat's")
        let back = held.take(account: "aa", chat: "x")
        XCTAssertEqual(back?.back(into: "three", mentions: ChatMentionTokens()).text, "one\ntwo\nthree")
        XCTAssertEqual(back?.items, [7])
        XCTAssertNil(held.take(account: "aa", chat: "x"), "handed over once")
    }

    func testAFailedMessageComesBackAheadOfWhatWasTypedAfterIt() {
        var held = ChatHeldSends<Int>()
        held.hold(words: words("typed since"), account: "aa", chat: "x")
        held.hold(words: words("failed"), items: [7], account: "aa", chat: "x", ahead: true)
        XCTAssertEqual(held.take(account: "aa", chat: "x")?.back(into: "now", mentions: ChatMentionTokens()).text,
                       "failed\ntyped since\nnow")
    }

    func testNothingToKeepHoldsNothing() {
        var held = ChatHeldSends<Int>()
        XCTAssertFalse(held.hold(words: words("  "), account: "aa", chat: "x"))
        XCTAssertNil(held.take(account: "aa", chat: "x"))
    }

    // MARK: - The two chats use it

    func testTheChatsNeverWriteFailedWordsOverTheBox() throws {
        let dm = try AppSource.read("Views/DMThreadView.swift")
        XCTAssertFalse(dm.contains("messageInput = words"))
        XCTAssertTrue(dm.contains("(messageInput, mentions) = words.back(into: messageInput, mentions: mentions)"))
        let group = try AppSource.read("Views/Groups/GroupChatView.swift")
        XCTAssertFalse(group.contains("if draft.isEmpty { draft = typed"))
        XCTAssertTrue(group.contains("(draft, mentions) = words.back(into: draft, mentions: mentions)"))
    }
}
