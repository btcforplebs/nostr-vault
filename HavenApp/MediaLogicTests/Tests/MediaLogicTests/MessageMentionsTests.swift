import XCTest
@testable import MediaLogic

/// Mentions in a DM or group message: `@Name` only for names we hold, a
/// short stub for anyone else, and the rest of the text as written.
final class MessageMentionsTests: XCTestCase {
    private let alice = String(repeating: "ab", count: 32)
    private let bob = String(repeating: "cd", count: 32)

    private func npub(_ hex: String) -> String {
        Bech32.encode(hrp: "npub", data: Bech32.hexToData(hex)!)!
    }

    private func nprofile(_ hex: String) -> String {
        var tlv = Bech32.encodeTLV(type: 0, data: Bech32.hexToData(hex)!)
        tlv += Bech32.encodeTLV(type: 1, data: Data("wss://relay.example".utf8))
        return Bech32.encode(hrp: "nprofile", data: tlv)!
    }

    func testNpubAndNprofileBothDecode() {
        let text = "hi nostr:\(npub(alice)) and nostr:\(nprofile(bob))!"
        XCTAssertEqual(MessageMentions.mentions(in: text).map(\.pubkey), [alice, bob])
    }

    func testKnownNameShownStrangerStubbed() {
        let text = "hi nostr:\(npub(alice)) and nostr:\(npub(bob))"
        let names = MessageMentions.names(in: text) { $0 == self.alice ? "Alice" : nil }
        XCTAssertEqual(names, [alice: "Alice"])
        let shown = MessageMentions.plain(text, names: names)
        XCTAssertEqual(shown, "hi @Alice and @" + npub(bob).prefix(12) + "…")
    }

    func testAttributedLinksMentionToItsProfile() {
        let id = npub(alice)
        let out = MessageMentions.attributed("yo nostr:\(id) see https://example.com", names: [alice: "Alice"])
        XCTAssertEqual(String(out.characters), "yo @Alice see https://example.com")
        let links = out.runs.compactMap(\.link)
        XCTAssertEqual(links, [URL(string: "nostr:\(id)")!, URL(string: "https://example.com")!])
        XCTAssertEqual(MessageMentions.profile(from: links[0]), alice)
        XCTAssertNil(MessageMentions.profile(from: links[1]))
    }

    func testBrokenMentionStaysAsWritten() {
        let text = "nostr:npub1notreal"
        XCTAssertTrue(MessageMentions.mentions(in: text).isEmpty)
        XCTAssertEqual(MessageMentions.plain(text, names: [:]), text)
    }

    func testNoMentionIsUntouched() {
        XCTAssertEqual(MessageMentions.plain("just words", names: [:]), "just words")
    }
}
