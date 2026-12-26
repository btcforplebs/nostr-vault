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

    // MARK: - Note links

    private func note1(_ hex: String) -> String {
        Bech32.encode(hrp: "note", data: Bech32.hexToData(hex)!)!
    }

    private func nevent(_ hex: String) -> String {
        var tlv = Bech32.encodeTLV(type: 0, data: Bech32.hexToData(hex)!)
        tlv += Bech32.encodeTLV(type: 1, data: Data("wss://relay.example".utf8))
        return Bech32.encode(hrp: "nevent", data: tlv)!
    }

    private func naddr(kind: UInt32, author: String, d: String) -> String {
        var tlv = Bech32.encodeTLV(type: 0, data: Data(d.utf8))
        tlv += Bech32.encodeTLV(type: 2, data: Bech32.hexToData(author)!)
        tlv += Bech32.encodeTLV(type: 3, data: withUnsafeBytes(of: kind.bigEndian) { Data($0) })
        return Bech32.encode(hrp: "naddr", data: tlv)!
    }

    func testNoteNeventAndNaddrBecomeNoteLinks() {
        let n = note1(alice), e = nevent(bob), a = naddr(kind: 30023, author: alice, d: "post")
        let text = "see nostr:\(n) and nostr:\(e) and nostr:\(a)"
        let links = MessageMentions.noteLinks(in: text)
        XCTAssertEqual(links.map(\.bech32), [n, e, a])
        XCTAssertEqual(links.map(\.isGroup), [false, false, false])
        let out = MessageMentions.attributed(text, names: [:])
        XCTAssertEqual(String(out.characters), "see Note and Note and Note")
        let urls = out.runs.compactMap(\.link)
        XCTAssertEqual(urls.compactMap { MessageMentions.noteID(from: $0) }, [n, e, a])
        XCTAssertTrue(urls.allSatisfy { MessageMentions.profile(from: $0) == nil })
    }

    func testGroupNaddrReadsGroupAndIsLeftToTheGroupRoute() {
        let g = naddr(kind: 39000, author: alice, d: "room")
        let links = MessageMentions.noteLinks(in: "join nostr:\(g)")
        XCTAssertEqual(links.map(\.isGroup), [true])
        let out = MessageMentions.attributed("join nostr:\(g)", names: [:])
        XCTAssertEqual(String(out.characters), "join Group")
        let url = out.runs.compactMap(\.link).first!
        XCTAssertNil(MessageMentions.noteID(from: url), "a group opens the group, not a note")
    }

    func testMentionsAndNoteLinksKeepTheirOrder() {
        let text = "nostr:\(note1(bob)) by nostr:\(npub(alice))"
        let out = MessageMentions.attributed(text, names: [alice: "Alice"])
        XCTAssertEqual(String(out.characters), "Note by @Alice")
        let urls = out.runs.compactMap(\.link)
        XCTAssertEqual(MessageMentions.noteID(from: urls[0]), note1(bob))
        XCTAssertEqual(MessageMentions.profile(from: urls[1]), alice)
    }

    func testBadChecksumNoteLinkStaysAsWritten() {
        var n = note1(alice)
        n.removeLast()
        n += n.hasSuffix("q") ? "p" : "q"
        let text = "nostr:\(n)"
        XCTAssertTrue(MessageMentions.noteLinks(in: text).isEmpty)
        XCTAssertEqual(String(MessageMentions.attributed(text, names: [:]).characters), text)
    }

    func testLinkedNoteIDsAreHexDeduped() {
        let text = "nostr:\(note1(alice)) nostr:\(nevent(alice)) nostr:\(nevent(bob)) nostr:\(naddr(kind: 1, author: bob, d: "x"))"
        XCTAssertEqual(MessageMentions.linkedNoteIDs(in: text), [alice, bob])
    }

    func testUppercaseNoteLinkOpensLowercased() {
        let n = note1(alice)
        let url = URL(string: "nostr:" + n.uppercased())!
        XCTAssertEqual(MessageMentions.noteID(from: url), n)
    }

    func testOtherLinksOpenNoNote() {
        XCTAssertNil(MessageMentions.noteID(from: URL(string: "https://example.com")!))
        XCTAssertNil(MessageMentions.noteID(from: URL(string: "nostr:\(npub(alice))")!))
    }
}
