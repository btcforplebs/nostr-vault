import XCTest
@testable import MediaLogic

/// Logen 2026-12-30: while writing, a post's code without `nostr:` gets a bar,
/// "Show the post" or "Keep as a link". Not choosing leaves the link.
final class PlainPostCodesTests: XCTestCase {
    private typealias F = MessageLinkFixtures

    func testTheBarComesForAPlainPostOnly() {
        for code in [F.nevent(), F.note(), F.naddr(30023)] {
            for text in [code, "read \(code) now", "@" + code, "(\(code)).", code.uppercased(), "a\n\(code)"] {
                XCTAssertEqual(PlainPostCodes.codes(in: text), [code], text)
            }
            let typo = String(code.dropLast()) + (code.hasSuffix("q") ? "p" : "q")
            for text in ["nostr:" + code, "NOSTR:" + code, "https://njump.me/" + code, "https://nostrvault.app/thread/" + code, typo] {
                XCTAssertEqual(PlainPostCodes.codes(in: text), [], text)
            }
        }
        for text in ["", "note1st", F.npub(F.alice), F.nprofile(F.alice), F.naddr(39000)] {
            XCTAssertEqual(PlainPostCodes.codes(in: text), [], text)
        }
        XCTAssertEqual(PlainPostCodes.codes(in: "\(F.note()) \(F.nevent()) \(F.note())"), [F.note(), F.nevent()], "once each, in order")
    }

    /// What the bar writes is what the feed frames and the post tags; the other code stays a link.
    func testShowThePostMakesItAQuote() {
        let code = F.nevent(), other = F.note(F.bob)
        let text = "read \(code), then @\(code) and \(other)"
        let shown = PlainPostCodes.showing(code, in: text)
        XCTAssertEqual(shown, "read nostr:\(code), then nostr:\(code) and \(other)")
        XCTAssertEqual(PlainPostCodes.codes(in: shown), [other])
        XCTAssertEqual(QuoteReference.noteQuoteTags(in: shown) { _ in F.alice }.first?[1], F.postID)
        XCTAssertEqual(MessageLinks.split(shown).cards.map(\.id), [F.postID])
        XCTAssertEqual(PlainPostCodes.showing(code, in: shown), shown)
    }

    func testTheCursorKeepsItsPlace() throws {
        let code = F.nevent()
        for text in ["🧡 a \(code) mid \(code) end", "@\(code) x \(code.uppercased())", code, "\(code)\n"] {
            let shown = PlainPostCodes.showing(code, in: text)
            let old = text as NSString, new = shown as NSString
            let inside = PlainPostCodes.ranges(of: code, in: text)
            for at in 0...old.length where !inside.contains(where: { $0.location < at && at < NSMaxRange($0) }) {
                let caret = ComposeTextView.caret(after: text, becomes: shown, from: NSRange(location: at, length: 0))
                XCTAssertEqual(caret.length, 0)
                XCTAssertEqual(new.substring(to: caret.location), PlainPostCodes.showing(code, in: old.substring(to: at)), "\(at) in \(text)")
            }
        }
        let text = "a \(code) b", end = text.utf16.count
        XCTAssertEqual(ComposeTextView.caret(after: text, becomes: PlainPostCodes.showing(code, in: text), from: NSRange(location: 0, length: end)),
                       NSRange(location: 0, length: end + 6), "a selection stays one")
        XCTAssertNil(PlainPostCodes.selection(NSRange(location: 0, length: 0), after: text, becomes: text + "!"), "typing is not this")
    }

    /// Post and Send never look at the bar, so no choice posts the words as written.
    func testPostAndSendWorkWithoutChoosing() throws {
        let text = "read \(F.nevent())"
        XCTAssertEqual(QuoteReference.noteQuoteTags(in: text) { _ in F.alice }, [])
        XCTAssertEqual(MessageLinks.split(text).cards, [])
        for file in ["Views/Compose/ComposeView+Posting.swift", "Views/Compose/ComposeView.swift", "Views/DMThreadView.swift"] {
            let source = try AppSource.read(file)
            XCTAssertFalse(source.contains("plainRef") || source.contains("PlainPostCodes"), file)
        }
        let canSend = try AppSource.part(of: "Views/DM/DMComposerBar.swift", from: "private var canSend", to: "\n    }\n")
        XCTAssertFalse(canSend.contains("lain"))
    }

    /// Every composer has the bar.
    func testPostsRepliesAndMessagesHaveIt() throws {
        for file in ["Views/Compose/ComposeView+Chrome.swift", "Views/DM/DMComposerBar.swift", "Views/Groups/GroupChatView.swift"] {
            XCTAssertTrue(try AppSource.read(file).contains(".plainRefBar(text: $"), file)
        }
    }

    /// A draft with a plain code comes back as written.
    func testADraftComesBackUnchanged() throws {
        let text = "read \(F.nevent()) and \(F.naddr(30023))"
        let chats = DMDrafts()
        chats.set(text, account: "aa", counterparty: "bb")
        XCTAssertEqual(chats.text(account: "aa", counterparty: "bb"), text)
        let reopened = try AppSource.part(of: "Views/Compose/ComposeView+Mentions.swift", from: "func convertNostrToMentions", to: "\n    }\n")
        XCTAssertTrue(reopened.contains(#""nostr:(npub1[a-z0-9]+|nprofile1[a-z0-9]+)""#), "people only")
    }
}
