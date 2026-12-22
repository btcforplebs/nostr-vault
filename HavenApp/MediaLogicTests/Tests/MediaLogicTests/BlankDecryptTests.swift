import XCTest
@testable import MediaLogic

/// A signer that answers a decrypt with nothing and then works: the private
/// part of a list (bookmarks 10003, groups 10009, podcasts 10054) must not be
/// taken for empty and written over. Stand-in ciphers, no keys.
final class BlankDecryptTests: XCTestCase {
    private static func seal(_ text: String, _ nip04: Bool = false) -> String {
        Data(text.utf8).base64EncodedString() + (nip04 ? "?iv=AA==" : "")
    }
    private static func open(_ sealed: String) -> String {
        String(decoding: Data(base64Encoded: sealed.replacingOccurrences(of: "?iv=AA==", with: "")) ?? Data(), as: UTF8.self)
    }

    /// Answers the first `blanks` decrypts with `blank`, then opens for real.
    private final class Signer {
        var blanks: Int
        let blank: String
        var sealed = 0
        init(blanks: Int, blank: String = "") { self.blanks = blanks; self.blank = blank }
        func decrypt(_ text: String, _ nip04: Bool) -> String {
            if blanks > 0 { blanks -= 1; return blank }
            return BlankDecryptTests.open(text)
        }
        func encrypt(_ text: String, _ nip04: Bool = false) -> String { sealed += 1; return BlankDecryptTests.seal(text, nip04) }
    }

    private func ref(_ id: String) -> GroupRef {
        guard case .success(let r) = GroupRef.make(relay: "wss://r.example.com", groupId: id) else { fatalError(id) }
        return r
    }

    private let links = (1...50).map { ["r", "https://x.example/\($0)"] }
    private let groups = (1...50).map { ["group", "g\($0)", "wss://r.example.com"] }
    private let shows = (1...50).map { ["url", "https://x.example/\($0).xml"] }

    // MARK: - Bookmarks (Share, Save for later)

    private func save(_ content: String, privately: Bool = true, _ s: Signer) async -> BookmarkShareTags.Saved {
        await BookmarkShareTags.saving("https://new.example/", tags: [["e", "aa"]], content: content, privately: privately,
                                       decrypt: s.decrypt, encrypt: s.encrypt)
    }

    func testBookmarkBlankAnswerPublishesNothing() async {
        for nip04 in [false, true] {
            let content = Self.seal(BookmarkShareTags.json(links), nip04)
            for blank in ["", " \n"] {
                for privately in [true, false] {
                    let s = Signer(blanks: 1, blank: blank)
                    let got = await save(content, privately: privately, s)
                    XCTAssertEqual(got, .cannotOpen)
                    XCTAssertEqual(s.sealed, 0, "nothing encrypted")
                }
            }
            // The next try, with the signer answering, keeps all 50.
            guard case .list(let tags, let sealed) = await save(content, Signer(blanks: 0)) else { return XCTFail("not saved") }
            XCTAssertEqual(tags, [["e", "aa"]])
            XCTAssertEqual(BookmarkShareTags.privateTags(plaintext: Self.open(sealed)), links + [["r", "https://new.example/"]])
            XCTAssertEqual(sealed.contains("?iv="), nip04)
        }
    }

    func testBookmarkBlankEncryptAnswerPublishesNothing() async {
        let s = Signer(blanks: 0)
        let got = await BookmarkShareTags.saving("https://new.example/", tags: [], content: Self.seal(BookmarkShareTags.json(links)),
                                                 privately: true, decrypt: s.decrypt, encrypt: { _, _ in "" })
        XCTAssertEqual(got, .cannotSeal)
    }

    func testFirstPrivateBookmarkNeedsNoDecrypt() async {
        guard case .list(_, let sealed) = await save("", Signer(blanks: 1)) else { return XCTFail("not saved") }
        XCTAssertEqual(Self.open(sealed), #"[["r","https://new.example/"]]"#)
    }

    // MARK: - Groups

    private func write(_ tags: [[String]], _ content: String, joins: [String], leaves: [String] = [], hidden: Set<String>,
                       _ s: Signer) async -> (tags: [[String]], content: String, privateTags: [[String]]?) {
        await GroupList10009.rewritten(tags: tags, content: content, joins: joins.map { .init(ref: ref($0), name: nil) },
                                       leaves: Set(leaves.map(ref)), hidden: { hidden.contains($0.groupId) },
                                       decrypt: s.decrypt, encrypt: { s.encrypt($0) })
    }

    func testGroupBlankAnswerKeepsThePrivatePart() async throws {
        let content = Self.seal(String(decoding: try JSONEncoder().encode(groups), as: UTF8.self))
        let tags = [["group", "moves", "wss://r.example.com"], ["r", "x"]]
        let s = Signer(blanks: 1)
        // A private group joined, and a public entry for one that turned private.
        let out = await write(tags, content, joins: ["new", "moves"], hidden: ["new", "moves"], s)
        XCTAssertEqual(out.tags, tags, "its public entry isn't dropped with nowhere to go")
        XCTAssertEqual(out.content, content)
        XCTAssertNil(out.privateTags, "unreadable, so the groups shown before stay")
        XCTAssertEqual(s.sealed, 0)

        let next = await write(tags, content, joins: ["new", "moves"], hidden: ["new", "moves"], Signer(blanks: 0))
        XCTAssertEqual(next.tags, [["r", "x"]])
        XCTAssertEqual(next.privateTags?.count, 52)
        XCTAssertEqual(GroupList10009.privateTags(plaintext: Self.open(next.content)), next.privateTags)
    }

    func testGroupPublicChangesStillGoOutWithThePrivatePartAsItWas() async throws {
        let content = Self.seal(String(decoding: try JSONEncoder().encode(groups), as: UTF8.self))
        let out = await write([["group", "old", "wss://r.example.com"]], content, joins: ["open"], leaves: ["old"], hidden: [],
                              Signer(blanks: 1))
        XCTAssertEqual(out.tags, [["group", "open", "wss://r.example.com"]])
        XCTAssertEqual(out.content, content)
    }

    func testLeavingTheLastPrivateGroupEmptiesThePart() async {
        let content = Self.seal(#"[["group","g","wss://r.example.com"]]"#)
        let out = await write([], content, joins: [], leaves: ["g"], hidden: ["g"], Signer(blanks: 0))
        XCTAssertEqual(out.content, "")
        XCTAssertEqual(out.privateTags, [])
    }

    // MARK: - Podcasts

    func testPodcastBlankAnswerPublishesNothing() async throws {
        let content = Self.seal(String(decoding: try JSONEncoder().encode(shows), as: UTF8.self))
        let new = PodcastSubscription.feed("https://new.example/f")
        let tags = [["url", "https://public.example/f"]]
        let cases: [([[String]], PodcastSubscriptionList.Change)] = [([], .add(new)), (tags, .share(false)), (tags, .share(true))]
        for (tags, change) in cases {
            let s = Signer(blanks: 1)
            let got = await PodcastSubscriptionList.rewritten(tags: tags, content: content, change: change, shareWhenEmpty: false,
                                                              decrypt: s.decrypt, encrypt: { s.encrypt($0) })
            XCTAssertEqual(got, .cannotOpen)
            XCTAssertEqual(s.sealed, 0)
        }
        let s = Signer(blanks: 0)
        let next = await PodcastSubscriptionList.rewritten(tags: [], content: content, change: .add(new), shareWhenEmpty: false,
                                                           decrypt: s.decrypt, encrypt: { s.encrypt($0) })
        guard case .list(_, let sealed) = next else { return XCTFail("not saved") }
        XCTAssertEqual(PodcastSubscriptionList.privateTags(plaintext: Self.open(sealed)), shows + [new.tag])
    }
}
