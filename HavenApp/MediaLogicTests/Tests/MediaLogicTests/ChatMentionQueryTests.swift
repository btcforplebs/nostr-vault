import XCTest
@testable import MediaLogic

/// @ suggestions in a chat composer: the @word at the caret, members only,
/// nprofile inserted, p tags in groups only.
final class ChatMentionQueryTests: XCTestCase {
    private let alice = String(repeating: "ab", count: 32)
    private let bob = String(repeating: "cd", count: 32)
    private let me = String(repeating: "ef", count: 32)

    func testTokenAtTheEnd() {
        XCTAssertEqual(ChatMentionQuery.token(old: "hi @al", new: "hi @ali"), .init(start: 3, end: 7, query: "ali"))
        XCTAssertEqual(ChatMentionQuery.token(old: "", new: "@"), .init(start: 0, end: 1, query: ""))
    }

    func testTokenInTheMiddle() {
        XCTAssertEqual(ChatMentionQuery.token(old: "hi @b there", new: "hi @bo there"), .init(start: 3, end: 6, query: "bo"))
    }

    func testNoTokenForEmailOrAfterSpace() {
        XCTAssertNil(ChatMentionQuery.token(old: "me@ho", new: "me@hos"))
        XCTAssertNil(ChatMentionQuery.token(old: "@al", new: "@al "))
        XCTAssertNil(ChatMentionQuery.token(old: "hi", new: "hi!"))
    }

    func testSuggestionsMembersOnlyBestFirstNeverMe() {
        let members = [(pubkey: bob, name: "Bob Alison"), (pubkey: alice, name: "Alice"), (pubkey: me, name: "Al Me")]
        XCTAssertEqual(ChatMentionQuery.suggestions("al", members: members, me: me), [alice, bob])
        XCTAssertEqual(ChatMentionQuery.suggestions("", members: members, me: me), [alice, bob])
        XCTAssertEqual(ChatMentionQuery.suggestions("zed", members: members, me: me), [])
    }

    func testInsertWritesNprofileThatDecodesWithRelay() throws {
        let token = try XCTUnwrap(ChatMentionQuery.token(old: "yo @al", new: "yo @ali"))
        let out = try XCTUnwrap(ChatMentionQuery.insert(token, pubkey: alice, relay: "wss://groups.example", into: "yo @ali"))
        XCTAssertTrue(out.hasPrefix("yo nostr:nprofile1"))
        XCTAssertTrue(out.hasSuffix(" "))
        XCTAssertEqual(MessageMentions.mentions(in: out).map(\.pubkey), [alice])
        // Typing after the pick opens nothing.
        XCTAssertNil(ChatMentionQuery.token(old: "yo @ali", new: out))
    }

    func testGroupTagsGetOnePPerMentionNeverMe() throws {
        let ref = GroupRef(relayURL: "wss://groups.example", groupId: "g1")
        let a = try XCTUnwrap(ChatMentionQuery.nprofile(alice, relay: nil))
        let m = try XCTUnwrap(ChatMentionQuery.nprofile(me, relay: nil))
        let text = "nostr:\(a) and nostr:\(a) and nostr:\(m)"
        XCTAssertEqual(GroupFrames.chatTags(ref, mentioning: text, me: me), [["h", "g1"], ["p", alice]])
        XCTAssertEqual(GroupFrames.chatTags(ref, mentioning: "plain", me: me), [["h", "g1"]])
    }
}
