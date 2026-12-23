import XCTest
@testable import MediaLogic

/// A signer that answers a decrypt with nothing and then works, or answers an
/// encrypt with something that isn't the ciphertext asked for: the private part
/// of a list (bookmarks 10003, groups 10009, podcasts 10054) must not be
/// written over. Stand-in ciphers, no keys.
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

    /// Encrypt answers that must never be published, for a part in either scheme.
    private static let badSeals: [(name: String, encrypt: (String, Bool) -> String)] = [
        ("nothing", { _, _ in "" }), ("blank", { _, _ in " \n" }),
        ("an error text", { _, _ in "error: denied" }),
        ("an error text with ?iv=", { _, _ in "error?iv=denied" }),
        ("the plaintext", { text, _ in text }),
        ("other tags", { _, nip04 in seal(#"[["p","aa"]]"#, nip04) }),
        ("the other scheme", { text, nip04 in seal(text, !nip04) }),
    ]

    func testABadEncryptAnswerPublishesNothing() async throws {
        let s = Signer(blanks: 0)
        // Opens anything: also a signer that echoes both ways.
        let echo: (String, Bool) -> String = { text, _ in text.hasPrefix("[") ? text : Self.open(text) }
        for decrypt in [s.decrypt, echo] {
            for bad in Self.badSeals {
                for nip04 in [false, true] {
                    let marks = Self.seal(BookmarkShareTags.json(links), nip04)
                    let saved = await BookmarkShareTags.saving("https://new.example/", tags: [], content: marks, privately: true,
                                                               decrypt: decrypt, encrypt: bad.encrypt)
                    XCTAssertEqual(saved, .cannotSeal, bad.name)

                    let list = Self.seal(String(decoding: try JSONEncoder().encode(groups), as: UTF8.self), nip04)
                    let tags = [["group", "moves", "wss://r.example.com"]]
                    let out = await GroupList10009.rewritten(tags: tags, content: list, joins: [.init(ref: ref("new"), name: nil)],
                                                             leaves: [], hidden: { _ in true }, decrypt: decrypt, encrypt: bad.encrypt)
                    XCTAssertEqual(out.tags, tags, bad.name)
                    XCTAssertEqual(out.content, list, bad.name)
                    XCTAssertEqual(out.privateTags, groups, bad.name)

                    let pods = Self.seal(String(decoding: try JSONEncoder().encode(shows), as: UTF8.self), nip04)
                    let got = await PodcastSubscriptionList.rewritten(tags: [], content: pods, change: .add(.feed("https://new.example/f")),
                                                                      shareWhenEmpty: false, decrypt: decrypt, encrypt: bad.encrypt)
                    XCTAssertEqual(got, .cannotSeal, bad.name)
                }
            }
        }
    }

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

    func testFirstPrivateBookmarkIsSavedOnceItOpensAgain() async {
        let unopened = await save("", Signer(blanks: 1))
        XCTAssertEqual(unopened, .cannotSeal)
        guard case .list(_, let sealed) = await save("", Signer(blanks: 0)) else { return XCTFail("not saved") }
        XCTAssertEqual(Self.open(sealed), #"[["r","https://new.example/"]]"#)
    }

    // MARK: - Groups

    private func write(_ tags: [[String]], _ content: String, joins: [String], leaves: [String] = [], hidden: Set<String>,
                       _ s: Signer) async -> (tags: [[String]], content: String, privateTags: [[String]]?) {
        await GroupList10009.rewritten(tags: tags, content: content, joins: joins.map { .init(ref: ref($0), name: nil) },
                                       leaves: Set(leaves.map(ref)), hidden: { hidden.contains($0.groupId) },
                                       decrypt: s.decrypt, encrypt: s.encrypt)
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

    /// Before a group's 39000 is in, it may be private: its join waits.
    func testAJoinOfAnUnknownGroupIsNeverWritten() async throws {
        let content = Self.seal(String(decoding: try JSONEncoder().encode(groups), as: UTF8.self))
        for blanks in [0, 1] {
            let out = await GroupList10009.rewritten(
                tags: [["r", "x"]], content: content,
                joins: [.init(ref: ref("secret"), name: "Secret Name"), .init(ref: ref("open"), name: nil)], leaves: [],
                hidden: { $0.groupId == "open" ? false : nil },
                decrypt: Signer(blanks: blanks).decrypt, encrypt: Signer(blanks: 0).encrypt)
            XCTAssertEqual(out.tags, [["r", "x"], ["group", "open", "wss://r.example.com"]])
            XCTAssertEqual(out.content, content)
        }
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
                                                              decrypt: s.decrypt, encrypt: s.encrypt)
            XCTAssertEqual(got, .cannotOpen)
            XCTAssertEqual(s.sealed, 0)
        }
        let s = Signer(blanks: 0)
        let next = await PodcastSubscriptionList.rewritten(tags: [], content: content, change: .add(new), shareWhenEmpty: false,
                                                           decrypt: s.decrypt, encrypt: s.encrypt)
        guard case .list(_, let sealed) = next else { return XCTFail("not saved") }
        XCTAssertEqual(PodcastSubscriptionList.privateTags(plaintext: Self.open(sealed)), shows + [new.tag])
    }
}
