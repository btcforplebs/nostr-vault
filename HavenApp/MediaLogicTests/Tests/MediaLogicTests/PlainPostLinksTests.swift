import XCTest
@testable import MediaLogic

/// Logen 2026-12-30: a post's code without `nostr:` is a short link in the
/// words. Nothing is framed or fetched for it; with `nostr:` it is the quoted
/// post it always was.
final class PlainPostLinksTests: XCTestCase {
    private typealias F = MessageLinkFixtures
    private var codes: [String] { [F.nevent(), F.note(), F.naddr(30023)] }

    private func post(_ text: String, kind: Int = 1, tags: [[String]] = []) -> FeedNote {
        FeedNote(id: F.bob, pubkey: F.alice, content: text, createdAt: Date(timeIntervalSince1970: 1), tags: tags, kind: kind)
    }

    func testTheLabelIsShort() {
        let code = F.nevent()
        XCTAssertEqual(PlainPostLinks.label(code), "nevent1qq…" + code.suffix(4))
    }

    /// The feed fetches and frames exactly `quotedEventIds`, and a post being
    /// sent tags exactly `identifiers`.
    func testAPlainCodeAsksForNothing() {
        for code in codes {
            for text in [code, "read \(code) now", "@" + code, "(\(code))", code.uppercased()] {
                XCTAssertEqual(post(text).quotedEventIds, [], text)
                XCTAssertEqual(QuoteReference.identifiers(in: text), [], text)
                XCTAssertEqual(QuoteReference.noteQuoteTags(in: text) { _ in F.alice }, [], text)
                XCTAssertNil(QuoteReference.articleQuoteSplit(text), text)
            }
        }
    }

    func testWithNostrItIsAQuoteAsBefore() {
        for code in codes {
            for text in ["nostr:" + code, "NOSTR:" + code, "read nostr:\(code) now"] {
                XCTAssertEqual(post(text).quotedEventIds.count, 1, text)
            }
        }
        XCTAssertEqual(post("nostr:\(F.note()) and \(F.naddr(30023))").quotedEventIds, [F.postID])
    }

    /// A post kept by an older build still names its plain code as a quote.
    func testAPostSavedByAnOlderBuildLosesTheFrame() throws {
        func reread(_ text: String, tags: [[String]] = [], kind: Int = 1) throws -> [String] {
            var saved = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(post(text, kind: kind, tags: tags))) as? [String: Any])
            saved["quotedEventIds"] = [F.postID]
            return try JSONDecoder().decode(FeedNote.self, from: JSONSerialization.data(withJSONObject: saved)).quotedEventIds
        }
        XCTAssertEqual(try reread("read \(F.nevent())"), [])
        XCTAssertEqual(try reread("read nostr:\(F.nevent())"), [F.postID])
        XCTAssertEqual(try reread("a line", tags: [["e", F.postID]], kind: 9802), [F.postID], "a highlight keeps its source")
    }

    func testThePlainCodeIsAShortLinkThatOpensThePost() throws {
        for code in codes {
            let shown = PlainPostLinks.linked(AttributedString("read \(code), then"))
            XCTAssertEqual(String(shown.characters), "read \(PlainPostLinks.label(code)), then")
            let link = try XCTUnwrap(shown.runs.compactMap(\.link).first)
            XCTAssertEqual(PlainPostLinks.code(in: link), code)
        }
        XCTAssertNil(PlainPostLinks.code(in: try XCTUnwrap(URL(string: "nostr:" + F.npub(F.alice)))))
        XCTAssertNil(PlainPostLinks.code(in: try XCTUnwrap(URL(string: "https://njump.me/" + F.note()))))
    }

    func testOtherTextStaysAsItIs() throws {
        let code = F.nevent()
        let typo = String(code.dropLast()) + (code.hasSuffix("q") ? "p" : "q")
        for text in ["https://njump.me/" + code, "https://nostrvault.app/thread/" + code, typo, "note1st", F.npub(F.alice), "plain"] {
            XCTAssertEqual(PlainPostLinks.linked(AttributedString(text)), AttributedString(text), text)
        }
        let markdown = try AttributedString(markdown: "`\(code)` and [the post](\(code))")
        let shown = PlainPostLinks.linked(markdown)
        XCTAssertEqual(String(shown.characters), "\(code) and the post", "code stays code, a link keeps its words")
        XCTAssertEqual(shown.runs.compactMap(\.link).compactMap(PlainPostLinks.code(in:)), [code])
    }

    /// The two places a tap goes, neither of which asks before it.
    func testATapOpensThePostInTheApp() throws {
        let route = try AppSource.part(of: "Views/WebViewer/InAppBrowser.swift", from: "static func route(", to: "\n    }\n")
        XCTAssertTrue(route.contains("PlainPostLinks.code(in: url)"))
        for bubble in ["Views/DM/MessageBubbleView.swift", "Views/Groups/GroupBubble.swift"] {
            XCTAssertTrue(try AppSource.read(bubble).contains("if MessagePostLinkView.open(url) { return .handled }"), bubble)
        }
        let page = try AppSource.read("Views/DM/MessagePostLinkView.swift")
        XCTAssertFalse(page.contains("NoteDetailViewWrapper("), "that one asks the relay named in the link")
        XCTAssertTrue(page.contains("MessageLinkLoader.shared.load(entry)"))
    }
}
