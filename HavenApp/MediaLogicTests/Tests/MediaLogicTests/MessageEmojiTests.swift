import XCTest
@testable import MediaLogic

/// Custom emoji in a message: kept with it, a picture only when this device
/// already has it, and `:name:` otherwise.
final class MessageEmojiTests: XCTestCase {
    private typealias F = MessageLinkFixtures
    private func tag(_ name: String) -> [String] { ["emoji", name, "https://e.example/\(name).png"] }
    private func emoji(_ names: String...) -> [CustomEmoji] { names.compactMap { CustomEmoji.from(tag: tag($0)) } }
    private func here(_ emoji: [CustomEmoji]) -> Set<String> { Set(emoji.map(\.url)) }

    private func words(_ pieces: [MessageEmoji.Piece]) -> String {
        pieces.map { if case .text(let t) = $0 { return String(t.characters) } else { return "*" } }.joined()
    }

    func testOnlyTheOnesItsWordsUseAreKept() {
        XCTAssertEqual(MessageEmoji.of("hi :cat: 12:30:45", tags: [tag("cat"), tag("dog"), ["p", F.alice]]), emoji("cat"))
        XCTAssertNil(MessageEmoji.of("hi", tags: [tag("cat")]))
        XCTAssertNil(MessageEmoji.of(":cat:", tags: []))
        XCTAssertNil(MessageEmoji.of("cat: is", tags: [tag("cat")]))
        XCTAssertNil(MessageEmoji.of(":cat:", tags: [["emoji", "cat", "file:///etc/x"]]))
        let many = (0..<50).map { "e\($0)" }
        XCTAssertEqual(MessageEmoji.of(many.map { ":\($0):" }.joined(), tags: many.map(tag))?.count, CustomEmoji.maxDrawnPerEvent)
    }

    /// The first tag of a name wins, and a bad one before it doesn't count.
    func testTheFirstGoodTagOfANameIsKept() {
        let other = ["emoji", "cat", "https://e.example/other.png"]
        XCTAssertEqual(MessageEmoji.of(":cat:", tags: [["emoji", "cat", "file:///x"], ["emoji"], tag("cat"), other]), emoji("cat"))
        XCTAssertEqual(MessageEmoji.of("a:cat::dog:b", tags: ["b", "dog", "a", "cat"].map(tag)), emoji("dog", "cat"))
    }

    /// A message made to be slow: thousands of names, each used and each tagged.
    func testItStopsAtTheLastOneItMayDraw() {
        let names = (0..<12_000).map { "e\($0)" }
        let text = ":" + names.joined(separator: ":") + ":", tags = names.map(tag)
        var slow = tags
        slow[30][2] = "https://e.example/" + String(repeating: "a", count: 40_000_000)
        let start = Date()
        XCTAssertEqual(MessageEmoji.of(text, tags: slow), names.prefix(30).compactMap { CustomEmoji.from(tag: tag($0)) })
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5, "the tag after the thirtieth is never read")
    }

    func testAPictureNeedsToBeHereAlready() {
        let cat = emoji("cat"), text = AttributedString("a :cat: b :dog:")
        XCTAssertEqual(MessageEmoji.pieces(text, emoji: cat, here: []), [.text(text)])
        XCTAssertEqual(words(MessageEmoji.pieces(text, emoji: cat, here: here(cat))), "a * b :dog:")
    }

    func testAtMostAHundredPictures() {
        let cat = emoji("cat")
        let pieces = MessageEmoji.pieces(AttributedString(String(repeating: ":cat:", count: 130)), emoji: cat, here: here(cat))
        XCTAssertEqual(pieces.filter { $0 == .picture(cat[0]) }.count, 100)
        XCTAssertEqual(words(pieces), String(repeating: "*", count: 100) + String(repeating: ":cat:", count: 30))
    }

    func testALinkAndANameKeepTheirWords() {
        let cat = emoji("cat"), url = "https://a.example/:cat:/x"
        let text = MessageLinks.attributed("\(url) :cat: \(F.npub(F.alice))", names: [F.alice: "Al :cat:"])
        let pieces = MessageEmoji.pieces(text, emoji: cat, here: here(cat))
        XCTAssertEqual(words(pieces), "\(url) * @Al :cat:")
        let links = pieces.flatMap { piece -> [URL] in
            if case .text(let t) = piece { return t.runs.compactMap(\.link) } else { return [] }
        }
        XCTAssertEqual(links.count, 2, "both still open")
    }

    func testTheyAreKeptWithTheMessage() throws {
        let kept = DMMessage(id: "1", senderPubkey: F.alice, content: ":cat:", timestamp: Date(timeIntervalSince1970: 1), isFromMe: false,
                             emoji: emoji("cat"))
        let data = try JSONEncoder().encode(kept)
        XCTAssertEqual(try JSONDecoder().decode(DMMessage.self, from: data).emoji, emoji("cat"))
        // A message stored before, or with none, has no field at all.
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        old["emoji"] = nil
        XCTAssertNil(try JSONDecoder().decode(DMMessage.self, from: JSONSerialization.data(withJSONObject: old)).emoji)
        let plain = DMMessage(id: "1", senderPubkey: F.alice, content: "x", timestamp: .now, isFromMe: false)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(plain), as: UTF8.self).contains("emoji"))
    }

    func testLongMessagesAreReadQuickly() {
        let names = (0..<400).map { "e\($0)" }, all = emoji("cat")
        for text in [":cat:", ":", "::cat", ":cat", "a:", ": cat :", ":" + names.joined(separator: "::") + ":"] {
            let long = String(String(repeating: text, count: 65_536 / text.utf8.count + 1).prefix(65_536))
            let start = Date()
            _ = MessageEmoji.of(long, tags: names.map(tag) + [tag("cat")])
            _ = MessageEmoji.pieces(AttributedString(long), emoji: all, here: here(all))
            XCTAssertLessThan(Date().timeIntervalSince(start), 1.5, String(text.prefix(8)))
        }
    }

    // MARK: - Source

    func testDrawingOneNeverLoadsIt() throws {
        let app = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("HavenApp")
        func source(_ path: String) throws -> String { try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8) }
        let view = try source("Views/DM/MessageWords.swift")
        for loads in ["loadImages", "URLSession", "MediaSessionService", "MediaEngine", ".session", "AsyncImage", "download(", "CustomEmojiText("] {
            XCTAssertFalse(view.contains(loads), loads)
        }
        for path in ["Views/DM/MessageBubbleView.swift", "Views/Groups/GroupBubble.swift"] {
            let bubble = try source(path)
            XCTAssertTrue(bubble.contains("MessageWords(text:"), path)
            XCTAssertFalse(bubble.contains("CustomEmojiText"), path)
        }
        XCTAssertTrue(try source("Views/DM/MessageBubbleView+Equatable.swift").contains("lhs.message.emoji == rhs.message.emoji"))
    }
}
