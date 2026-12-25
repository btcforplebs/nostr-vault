import XCTest
@testable import MediaLogic

/// Settings › Muted words: only the named `word` entries change on a kind
/// 10000 other clients edit too. Android: MutedWordsEditTest.
final class MutedWordsEditTests: XCTestCase {
    private static func seal(_ text: String, _ nip04: Bool) -> String {
        nip04 ? Data(text.utf8).base64EncodedString() + "?iv=AAAA" : "v2:" + Data(text.utf8).base64EncodedString()
    }

    private static func open(_ text: String, _ nip04: Bool) throws -> String {
        let body = nip04 ? String(text.prefix { $0 != "?" }) : String(text.dropFirst(3))
        guard let data = Data(base64Encoded: body), let out = String(data: data, encoding: .utf8) else { throw URLError(.cannotDecodeContentData) }
        return out
    }

    private static func part(_ tags: [[String]], nip04: Bool = false) -> String {
        let data = try! JSONSerialization.data(withJSONObject: tags, options: [.withoutEscapingSlashes])
        return seal(String(data: data, encoding: .utf8)!, nip04)
    }

    private func run(tags: [[String]] = [], content: String = "", add: [String] = [], remove: [String] = [],
                     publicly: Bool = false, known: Set<String> = [],
                     decrypt: ((String, Bool) throws -> String)? = nil,
                     encrypt: ((String, Bool) throws -> String)? = nil) async -> Result<MutedWordsEdit.Result, MutedWordsEdit.Failure> {
        await MutedWordsEdit.apply(tags: tags, content: content, add: add, remove: remove, publicly: publicly,
                                   knownPrivate: known,
                                   decrypt: { try (decrypt ?? Self.open)($0, $1) },
                                   encrypt: { try (encrypt ?? Self.seal)($0, $1) })
    }

    private func privateTags(_ content: String) throws -> [[String]] {
        try MuteList.privateTags(fromJSON: Self.open(content, MuteList.isNip04(content)))
    }

    func testNormalizedLowercasesTrimsAndJoinsSpaces() {
        XCTAssertEqual(MutedWordsEdit.normalized("  Big\n  Spoiler "), "big spoiler")
        XCTAssertNil(MutedWordsEdit.normalized("   "))
        XCTAssertNil(MutedWordsEdit.normalized("#"))
        XCTAssertNil(MutedWordsEdit.normalized(String(repeating: "a", count: MutedWordsEdit.maxLength + 1)))
    }

    func testPrivateAddStartsANip44PartAndKeepsEveryPublicTag() async throws {
        let tags = [["p", "aa"], ["t", "nsfw"], ["word", "public"], ["e", "ee"]]
        guard case .success(let out) = await run(tags: tags, add: ["Spoiler"]) else { return XCTFail() }
        XCTAssertEqual(out.tags, tags)
        XCTAssertFalse(MuteList.isNip04(out.content))
        XCTAssertEqual(try privateTags(out.content), [["word", "spoiler"]])
    }

    func testPrivateAddKeepsTheRestOfThePartAndItsScheme() async throws {
        let content = Self.part([["p", "bb"], ["word", "old"], ["x", "1", "2"]], nip04: true)
        guard case .success(let out) = await run(content: content, add: ["new"]) else { return XCTFail() }
        XCTAssertTrue(MuteList.isNip04(out.content))
        XCTAssertEqual(try privateTags(out.content), [["p", "bb"], ["word", "old"], ["x", "1", "2"], ["word", "new"]])
    }

    func testPublicAddGoesInTagsAndLeavesThePartAlone() async {
        let content = Self.part([["p", "bb"]])
        guard case .success(let out) = await run(tags: [["p", "aa"]], content: content, add: ["Word"], publicly: true)
        else { return XCTFail() }
        XCTAssertEqual(out.tags, [["p", "aa"], ["word", "word"]])
        XCTAssertEqual(out.content, content, "an unchanged part is not encrypted again")
    }

    func testMakingAPrivateWordPublicMovesIt() async throws {
        let content = Self.part([["word", "spoiler"], ["p", "bb"]])
        guard case .success(let out) = await run(content: content, add: ["spoiler"], publicly: true, known: ["spoiler"])
        else { return XCTFail() }
        XCTAssertEqual(out.tags, [["word", "spoiler"]])
        XCTAssertEqual(try privateTags(out.content), [["p", "bb"]])
    }

    func testMakingAPublicWordPrivateMovesIt() async throws {
        guard case .success(let out) = await run(tags: [["word", "spoiler"], ["p", "aa"]], add: ["spoiler"])
        else { return XCTFail() }
        XCTAssertEqual(out.tags, [["p", "aa"]])
        XCTAssertEqual(try privateTags(out.content), [["word", "spoiler"]])
    }

    func testRemoveTakesTheWordOutOfBothSidesInAnyCase() async throws {
        let content = Self.part([["word", "Spoiler"], ["word", "keep"]])
        guard case .success(let out) = await run(tags: [["word", "SPOILER "], ["t", "x"]], content: content,
                                                 remove: ["spoiler"], known: ["spoiler"]) else { return XCTFail() }
        XCTAssertEqual(out.tags, [["t", "x"]])
        XCTAssertEqual(try privateTags(out.content), [["word", "keep"]])
    }

    func testPrivateAddFailsWhenThePartCantBeOpened() async {
        let result = await run(content: Self.part([["p", "bb"]]), add: ["w"],
                               decrypt: { _, _ in throw URLError(.userAuthenticationRequired) })
        XCTAssertEqual(result, .failure(.privatePart))
    }

    func testRemovingAKnownPrivateWordFailsWhenThePartCantBeOpened() async {
        let result = await run(tags: [["word", "w"]], content: Self.part([["word", "w"]]), remove: ["w"], known: ["w"],
                               decrypt: { _, _ in throw URLError(.userAuthenticationRequired) })
        XCTAssertEqual(result, .failure(.privatePart))
    }

    func testRemovingAPublicWordStillWorksWhenThePartCantBeOpened() async {
        let content = Self.part([["p", "bb"]])
        let result = await run(tags: [["word", "w"], ["p", "aa"]], content: content, remove: ["w"],
                               decrypt: { _, _ in throw URLError(.userAuthenticationRequired) })
        XCTAssertEqual(result, .success(.init(tags: [["p", "aa"]], content: content)))
    }

    func testAPartThatIsNotAStringListIsNeverRewritten() async {
        let content = Self.seal(#"[["p","bb"],["word",1]]"#, false)
        let result = await run(content: content, add: ["w"])
        XCTAssertEqual(result, .failure(.privatePart))
    }

    func testASignerThatEchoesThePlaintextIsRefused() async {
        let result = await run(add: ["w"], encrypt: { text, _ in text })
        XCTAssertEqual(result, .failure(.privatePart))
    }

    func testASignerThatSwitchesSchemeIsRefused() async {
        let result = await run(content: Self.part([["p", "bb"]], nip04: true), add: ["w"],
                               encrypt: { text, _ in Self.seal(text, false) })
        XCTAssertEqual(result, .failure(.privatePart))
    }

    func testNothingToDo() async {
        let result = await run(add: ["  "])
        XCTAssertEqual(result, .failure(.nothingToDo))
    }

    func testMuteListSaysWhichSideAWordIsOn() {
        let list = MuteList(publicTags: [["word", "Pub"], ["word", "both"]], privateTags: [["word", "priv"], ["word", "both"]])
        XCTAssertEqual(list.publicWords, ["pub", "both"])
        XCTAssertEqual(list.privateWords, ["priv", "both"])
        XCTAssertEqual(Set(list.words), ["pub", "both", "priv"])
    }

    /// Tron #2663 F2: a word another app saved over `maxLength` can still be
    /// removed and moved.
    func testAWordLongerThanTheCapCanBeRemovedAndMoved() async throws {
        let long = String(repeating: "a", count: MutedWordsEdit.maxLength + 20)
        let content = Self.part([["p", "bb"], ["word", long]])
        guard case .success(let removed) = await run(tags: [["word", long], ["p", "aa"]], content: content,
                                                     remove: [long], known: [long]) else { return XCTFail() }
        XCTAssertEqual(removed.tags, [["p", "aa"]])
        XCTAssertEqual(try privateTags(removed.content), [["p", "bb"]])

        guard case .success(let moved) = await run(content: content, add: [long], publicly: true,
                                                   known: [long]) else { return XCTFail() }
        XCTAssertEqual(moved.tags, [["word", long]])
        XCTAssertEqual(try privateTags(moved.content), [["p", "bb"]])
    }

    /// A signer that answers with nothing hasn't opened the part. It was taken
    /// for an empty one, and the add wrote over every private block and word.
    func testABlankAnswerIsNotAnEmptyPart() async {
        for blank in ["", "  \n"] {
            let content = Self.part([["p", "bb"], ["word", "old"]], nip04: true)
            let added = await run(content: content, add: ["spoiler"], decrypt: { _, _ in blank })
            XCTAssertEqual(added, .failure(.privatePart))
            let removed = await run(tags: [["word", "old"]], content: content, remove: ["old"], known: ["old"], decrypt: { _, _ in blank })
            XCTAssertEqual(removed, .failure(.privatePart), "a known private word can't be said removed")
            let publicOnly = await run(tags: [["word", "w"]], content: content, remove: ["w"], decrypt: { _, _ in blank })
            XCTAssertEqual(publicOnly, .success(.init(tags: [], content: content)), "the part stays as it was")
        }
    }

    func testAnOpenedEmptyPartStillTakesAPrivateAdd() async throws {
        guard case .success(let out) = await run(content: Self.part([], nip04: true), add: ["spoiler"]) else { return XCTFail() }
        XCTAssertTrue(MuteList.isNip04(out.content))
        XCTAssertEqual(try privateTags(out.content), [["word", "spoiler"]])
    }

    func testABlankAnswerNeverSaysAPrivateBlockIsGone() async {
        let part = Self.part([["p", "bb"]])
        let edit = await ListMerge.removingPrivate(content: part, remove: ["bb"], knownPrivate: true,
                                                   decrypt: { _, _ in " " }, encrypt: { try Self.seal($0, $1) })
        XCTAssertEqual(edit, .failed)
        let add = await ListMerge.addingPrivate(content: part, add: ["cc"],
                                                decrypt: { _, _ in "" }, encrypt: { try Self.seal($0, $1) })
        XCTAssertEqual(add, .failed)
    }

    func testAnUnopenedPartKeepsThePrivateBlocksKnownSoFar() async {
        let bob = String(repeating: "b", count: 64)
        let known = MuteList(publicTags: [["t", "old"]], privateTags: [["p", bob], ["word", "secret"]])
        for answer in ["", nil] as [String?] {
            let open: (String) async throws -> String = { _ in
                guard let answer else { throw URLError(.timedOut) }
                return answer
            }
            let read = await MuteList.read(tags: [["word", "pub"]], content: "v2:x", decrypt44: open, decrypt04: open).keepingPrivate(of: known)
            XCTAssertEqual(read.privatePubkeys, [bob])
            XCTAssertEqual(Set(read.words), ["pub", "secret"])
            XCTAssertEqual(read.hashtags, [], "public entries follow the new list")
            XCTAssertFalse(read.privateNote.isEmpty, "still counts as not opened, so it is tried again")
        }
        XCTAssertEqual(MuteList(publicTags: []).keepingPrivate(of: known).privatePubkeys, [], "an opened list replaces them")
    }

    func testAnUnopenedPartKeepsThePrivateHashtagsAndThreads() {
        let thread = String(repeating: "e", count: 64), old = String(repeating: "d", count: 64)
        let known = MuteList(publicTags: [["t", "gone"], ["e", old]], privateTags: [["t", "#Secret"], ["e", thread]])
        // As the app does it: the public part first, then the read that failed.
        let first = MuteList.publicFirst(publicTags: [["t", "new"]], previous: known)
        for previous in [known, first] {
            let read = MuteList(publicTags: [["t", "new"]], privateNote: "signer off").keepingPrivate(of: previous)
            XCTAssertEqual(read.hashtags, ["new", "secret"], "a public one that was removed goes")
            XCTAssertEqual(read.threads, [thread])
            XCTAssertEqual(read.keepingPrivate(of: read).hashtags, ["new", "secret"], "and after the next try")
        }
        XCTAssertEqual(MuteList(publicTags: []).keepingPrivate(of: known).hashtags, [])
    }
}
