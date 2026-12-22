import XCTest
@testable import MediaLogic

/// Private bookmarks (the encrypted part of kind 10003): what each tap writes,
/// and that nothing is written when the signer can't decrypt or encrypt.
final class BookmarkPrivateEditTests: XCTestCase {
    private struct Refused: Error {}
    private let id = String(repeating: "a", count: 64), pk = String(repeating: "b", count: 64)
    private var note: BookmarkList.Entry { .event(id) }

    /// Stand-in ciphers: base64 with the scheme's mark, so each opens only its own.
    private static func seal(_ s: String, _ nip04: Bool) -> String {
        Data((nip04 ? "04" : "44").appending(s).utf8).base64EncodedString() + (nip04 ? "?iv=x" : "")
    }
    private static func open(_ s: String, _ nip04: Bool) throws -> String {
        guard let data = Data(base64Encoded: s.replacingOccurrences(of: "?iv=x", with: "")) else { throw Refused() }
        let text = String(decoding: data, as: UTF8.self)
        guard text.hasPrefix(nip04 ? "04" : "44") else { throw Refused() }
        return String(text.dropFirst(2))
    }
    private func sealed(_ tags: [[String]], nip04: Bool = false) -> String { Self.seal(BookmarkShareTags.json(tags), nip04) }

    private func edit(_ tags: [[String]], _ content: String, _ change: BookmarkList.Change, checked: Bool = false,
                      decrypt: @escaping (String, Bool) async throws -> String = { try BookmarkPrivateEditTests.open($0, $1) },
                      encrypt: @escaping (String, Bool) async throws -> String = { BookmarkPrivateEditTests.seal($0, $1) }) async -> BookmarkList.Edited {
        await BookmarkList.edited(tags: tags, content: content, note, change, checkedNotPrivate: checked, decrypt: decrypt, encrypt: encrypt)
    }

    func testBookmarkPrivatelyStartsANip44PartAndKeepsPublicTags() async {
        let tags = [["t", "nostr"], ["e", "other"]]
        let out = await edit(tags, "", .makePrivate)
        XCTAssertEqual(out, .list(tags: tags, content: sealed([["e", id]])))
    }

    func testBookmarkPrivatelyKeepsEveryPrivateTagAndTheScheme() async {
        let held = [["t", "x"], ["e", "one", "wss://hint"], ["r", "https://x/y"]]
        for nip04 in [false, true] {
            let out = await edit([], sealed(held, nip04: nip04), .makePrivate)
            XCTAssertEqual(out, .list(tags: [], content: sealed(held + [["e", id]], nip04: nip04)))
        }
    }

    func testMoveToPrivateTakesEveryPublicCopyOutAndKeepsTheHint() async {
        let tags = [["e", id, "wss://hint"], ["t", "x"], ["e", id.uppercased()], ["e", "other"]]
        let out = await edit(tags, sealed([["e", "one"]]), .makePrivate)
        XCTAssertEqual(out, .list(tags: [["t", "x"], ["e", "other"]], content: sealed([["e", "one"], ["e", id, "wss://hint"]])))
    }

    func testMoveToPrivateWhenAlreadyInBothOnlyDropsThePublicOne() async {
        let content = sealed([["e", id]])
        let out = await edit([["e", id], ["t", "x"]], content, .makePrivate)
        XCTAssertEqual(out, .list(tags: [["t", "x"]], content: content), "the private part isn't sealed again")
        let again = await edit([["t", "x"]], content, .makePrivate)
        XCTAssertEqual(again, .unchanged)
    }

    func testMoveToPublicPublishesOnlyTheId() async {
        let out = await edit([["t", "x"]], sealed([["e", id, "wss://secret", "my note"], ["e", "one"]]), .makePublic)
        XCTAssertEqual(out, .list(tags: [["t", "x"], ["e", id]], content: sealed([["e", "one"]])))
    }

    func testRemovingTheLastPrivateOneSealsAnEmptyListNotNothing() async {
        let out = await edit([["e", "other"]], sealed([["e", id]]), .removePrivate)
        XCTAssertEqual(out, .list(tags: [["e", "other"]], content: sealed([])))
        let none = await edit([["e", id]], "", .removePrivate)
        XCTAssertEqual(none, .unchanged, "a public copy isn't touched")
    }

    func testAnArticleMovesByItsAddress() async {
        let article = BookmarkList.Entry.address("30023:\(pk):my-post")
        let out = await BookmarkList.edited(tags: [article.tag], content: "", article, .makePrivate,
                                            decrypt: { try Self.open($0, $1) }, encrypt: { Self.seal($0, $1) })
        XCTAssertEqual(out, .list(tags: [], content: sealed([article.tag])))
    }

    func testASignerThatCannotDecryptChangesNothing() async {
        for change in [BookmarkList.Change.makePrivate, .makePublic, .removePrivate] {
            let out = await edit([["e", id]], sealed([["e", id]]), change, decrypt: { _, _ in throw Refused() })
            XCTAssertEqual(out, .cannotOpen, "\(change)")
        }
    }

    func testAPartThatIsNotAListOfTagsIsNeverWrittenOver() async {
        for plain in ["", " \n", "not json", #"{"e":"x"}"#, #"[["e",1]]"#, #"["e"]"#] {
            let out = await edit([], Self.seal(plain, false), .makePrivate)
            XCTAssertEqual(out, .cannotOpen, plain)
            let added = await edit([], Self.seal(plain, false), .add)
            XCTAssertEqual(added, .cannotOpen, "add: \(plain)")
        }
    }

    /// The signer answers the first decrypt with nothing, then works: the new
    /// part would open again fine, with every private bookmark gone (Tron, #4037).
    func testAnEmptyDecryptAnswerNeverWipesThePrivatePart() async {
        let held = (0..<50).map { ["e", "note\($0)"] }
        for change in [BookmarkList.Change.add, .makePrivate, .makePublic, .removePrivate] {
            var calls = 0
            let out = await edit([], sealed(held), change, decrypt: { s, nip04 in
                calls += 1
                return calls == 1 ? "" : try Self.open(s, nip04)
            })
            XCTAssertEqual(out, .cannotOpen, "\(change)")
        }
    }

    func testASignerThatCannotEncryptChangesNothing() async {
        let tags = [["e", id]], content = sealed([["e", "one"]])
        let bad: [(String, (String, Bool) async throws -> String)] = [
            ("refuses", { _, _ in throw Refused() }),
            ("empty", { _, _ in "" }),
            ("another text", { _, nip04 in Self.seal("[]", nip04) }),
            ("the other scheme", { s, nip04 in Self.seal(s, !nip04) }),
        ]
        for (what, encrypt) in bad {
            let out = await edit(tags, content, .makePrivate, encrypt: encrypt)
            XCTAssertEqual(out, .cannotSeal, what)
        }
    }

    /// Encrypt and decrypt both hand the text back: it "opens again", but the
    /// bookmark would be readable by everyone.
    func testASignerThatEchoesThePlaintextIsRefused() async {
        let out = await edit([], "", .makePrivate, decrypt: { s, _ in s }, encrypt: { s, _ in s })
        XCTAssertEqual(out, .cannotSeal)
    }

    func testThePlainBookmarkNeverMakesAPrivateOnePublic() async {
        let content = sealed([["e", id]])
        let out = await edit([], content, .add)
        XCTAssertEqual(out, .alreadyPrivate)
        let other = sealed([["e", "one"]])
        let added = await edit([], other, .add)
        XCTAssertEqual(added, .list(tags: [["e", id]], content: other))
    }

    /// The note may be in the part that won't open, so a plain Bookmark is
    /// refused. Removing a public one needs no look and gives it back as it was.
    func testWithAnUnreadablePrivatePartAddIsRefusedAndRemoveKeepsIt() async {
        let decrypt: (String, Bool) async throws -> String = { _, _ in throw Refused() }
        let added = await edit([], " unreadable ", .add, decrypt: decrypt)
        XCTAssertEqual(added, .cannotOpen)
        let removed = await edit([["e", id]], " unreadable ", .remove, decrypt: decrypt)
        XCTAssertEqual(removed, .list(tags: [], content: " unreadable "))
    }

    func testACheckedListIsNotOpenedAgain() async {
        let out = await edit([], sealed([]), .add, checked: true, decrypt: { _, _ in XCTFail("asked the signer"); throw Refused() })
        XCTAssertEqual(out, .list(tags: [["e", id]], content: sealed([])))
    }
}
