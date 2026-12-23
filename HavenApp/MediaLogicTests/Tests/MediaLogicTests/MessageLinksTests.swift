import XCTest
@testable import MediaLogic

/// Test links: every kind of code, with a relay hint in those that can carry one.
enum MessageLinkFixtures {
    static let alice = String(repeating: "ab", count: 32)
    static let bob = String(repeating: "cd", count: 32)
    static let postID = String(repeating: "12", count: 32)
    static let hint = "wss://picked-by-the-sender.example"

    static func tlv(_ type: UInt8, _ data: Data) -> Data { Data([type, UInt8(data.count)]) + data }
    static func kindData(_ kind: Int) -> Data { Data([UInt8(kind >> 24 & 255), UInt8(kind >> 16 & 255), UInt8(kind >> 8 & 255), UInt8(kind & 255)]) }
    static func npub(_ hex: String) -> String { Bech32.encode(hrp: "npub", data: Bech32.hexToData(hex)!)! }
    static func nprofile(_ hex: String) -> String {
        Bech32.encode(hrp: "nprofile", data: tlv(0, Bech32.hexToData(hex)!) + tlv(1, Data(hint.utf8)))!
    }
    static func note(_ id: String = postID) -> String { Bech32.encode(hrp: "note", data: Bech32.hexToData(id)!)! }
    static func nevent(_ id: String = postID, author: String? = alice, kind: Int? = nil) -> String {
        var data = tlv(0, Bech32.hexToData(id)!) + tlv(1, Data(hint.utf8))
        if let author { data += tlv(2, Bech32.hexToData(author)!) }
        if let kind { data += tlv(3, kindData(kind)) }
        return Bech32.encode(hrp: "nevent", data: data)!
    }
    static func naddr(_ kind: Int, d: String = "slug", author: String = alice) -> String {
        Bech32.encode(hrp: "naddr", data: tlv(0, Data(d.utf8)) + tlv(1, Data(hint.utf8))
            + tlv(2, Bech32.hexToData(author)!) + tlv(3, kindData(kind)))!
    }
}

final class MessageLinksTests: XCTestCase {
    private typealias F = MessageLinkFixtures

    func testEveryWayOfWritingALinkIsACard() {
        for code in [F.naddr(30023), F.nevent(), F.note()] {
            for text in [code, "nostr:" + code, "NOSTR:" + code, "@" + code, code.uppercased(), code + ".", code + ",",
                         "https://nostrvault.app/thread/" + code, "https://www.nostrvault.app/thread/\(code)?x=1", "nostr://" + code] {
                let split = MessageLinks.split(text)
                XCTAssertEqual(split.cards.count, 1, text)
                XCTAssertEqual(split.text, "", text)
            }
        }
    }

    func testTheCodeLeavesTheWords() {
        let a = F.naddr(30023), n = F.note()
        XCTAssertEqual(MessageLinks.split("Read this nostr:\(a), then \(n). Bye").text, "Read this then Bye")
        XCTAssertEqual(MessageLinks.split("Look:\nnostr:\(a)\nnice").text, "Look:\nnice")
        XCTAssertEqual(MessageLinks.split("two  spaces\nkept \(n)").text, "two  spaces\nkept")
        XCTAssertEqual(MessageLinks.split("no link here  ").text, "no link here  ")
    }

    func testLabels() {
        let want: [Int: String] = [30023: "Article", 30024: "Article", 30311: "Live stream", 36787: "Song", 31337: "Song",
                                   30054: "Podcast", 30000: "List", 30007: "List", 30015: "List", 30030: "List", 34139: "List",
                                   39089: "List", 39092: "List", 30018: "Listing", 30020: "Listing", 30402: "Listing",
                                   30403: "Listing", 39000: "Group", 34235: "Post", 31234: "Nostr link", 30008: "Nostr link"]
        for (kind, label) in want {
            XCTAssertEqual(MessageLinks.split(F.naddr(kind)).cards.first?.label, label, "\(kind)")
        }
        for kind in [1, 6, 16, 20, 21, 22, 1068, 1111, 1222, 9802, 34235, 34236] {
            XCTAssertEqual(MessageLinks.split(F.nevent(kind: kind)).cards.first?.label, "Post", "\(kind)")
        }
        XCTAssertEqual(MessageLinks.split(F.note()).cards.first?.label, "Post")
        XCTAssertEqual(MessageLinks.split(F.nevent()).cards.first?.label, "Post")
        XCTAssertEqual(MessageLinks.split(F.nevent(kind: 7)).cards.first?.label, "Nostr link")
    }

    func testTheSamePostIsOneCardAndTenIsTheMost() {
        let same = MessageLinks.split("\(F.note()) and \(F.nevent(kind: 1))")
        XCTAssertEqual(same.cards.count, 1)
        XCTAssertEqual(same.cards.first?.author, F.alice, "what the second link adds is kept")
        XCTAssertEqual(same.text, "and")
        let many = (0..<12).map { "nostr:" + F.naddr(30023, d: "a\($0)") }.joined(separator: " ")
        let split = MessageLinks.split(many)
        XCTAssertEqual(split.cards.count, 10)
        XCTAssertEqual(split.text, "Article Article")
    }

    func testBrokenCodesAndOtherSitesStayAsWritten() {
        let code = F.nevent()
        let typo = String(code.dropLast()) + (code.hasSuffix("q") ? "p" : "q")
        for text in ["note1st", "nostr:nevent1qqqq", typo, "https://njump.me/\(code)", "https://x.example/?a=b,\(code)",
                     "https://x.example/?u=https://nostrvault.app/thread/\(code)"] {
            XCTAssertEqual(MessageLinks.split(text).text, text)
            XCTAssertTrue(MessageLinks.split(text).cards.isEmpty, text)
        }
    }

    func testBareNpubAndShareLinksAreMentionsForDisplay() {
        let id = F.npub(F.alice)
        for text in [id, "@" + id, "nostr:" + id, F.nprofile(F.alice), "https://nostrvault.app/p/" + id] {
            let names = MessageLinks.names(in: "hi \(text)!") { $0 == F.alice ? "Alice" : nil }
            XCTAssertEqual(MessageLinks.readable("hi \(text)!", names: names), "hi @Alice!", text)
            let shown = MessageLinks.attributed("hi \(text)!", names: names)
            XCTAssertEqual(String(shown.characters), "hi @Alice!", text)
            XCTAssertEqual(shown.runs.compactMap(\.link).compactMap(MessageMentions.profile(from:)), [F.alice], text)
        }
        XCTAssertEqual(MessageLinks.readable(id, names: [:]), "@" + id.prefix(12) + "…")
        for text in [id + ".fips", id + "@npub.cash", "https://njump.me/" + id] {
            XCTAssertEqual(MessageLinks.readable(text, names: [F.alice: "Alice"]), text)
        }
    }

    /// Reading a bare npub is for display: who a sent message tags, whose name
    /// a group looks up and who a mute lets through are as before.
    func testBareNpubChangesNothingButTheDisplay() throws {
        let bare = "hi \(F.npub(F.alice)) https://nostrvault.app/p/\(F.npub(F.alice))"
        let marked = "hi nostr:\(F.npub(F.alice))"
        XCTAssertTrue(MessageMentions.mentions(in: bare).isEmpty)
        XCTAssertFalse(GroupMuteRule.mentions(bare, me: F.alice))
        XCTAssertTrue(GroupMuteRule.mentions(marked, me: F.alice))
        XCTAssertFalse(GroupFrames.chatTags(try ref(), mentioning: bare, me: F.bob).contains { $0.contains(F.alice) })
        XCTAssertTrue(GroupFrames.chatTags(try ref(), mentioning: marked, me: F.bob).contains { $0.contains(F.alice) })
        XCTAssertEqual(GroupChatProfiles.wanted(try message(bare)), [F.bob])
        XCTAssertEqual(GroupChatProfiles.wanted(try message(marked)), [F.bob, F.alice])
    }

    private func ref() throws -> GroupRef { try GroupRef.make(relay: "wss://relay.example", groupId: "g").get() }

    private func message(_ content: String) throws -> GroupMessage {
        let event = GroupWireEvent(id: F.postID, pubkey: F.bob, createdAt: 1, kind: 9, tags: [["h", "g"]], content: content)
        return try XCTUnwrap(GroupMessage(event: event, ref: try ref(), me: String(repeating: "ef", count: 32)))
    }

    func testAReplyDropsItsParentsCode() {
        let code = "nostr:" + F.nevent()
        XCTAssertEqual(MessageLinks.withoutParentCode("\(code)\nI agree", replyTo: F.postID), "I agree")
        XCTAssertEqual(MessageLinks.withoutParentCode("\(code) I agree", replyTo: nil), "\(code) I agree")
        XCTAssertEqual(MessageLinks.withoutParentCode("\(code) I agree", replyTo: F.bob), "\(code) I agree", "another post is a card")
        XCTAssertEqual(MessageLinks.withoutParentCode(code, replyTo: F.postID), code)
    }

    func testPreviewsAreWordsNeverACode() {
        let names = [F.alice: "Alice"]
        XCTAssertEqual(MessagePreview.text("nostr:" + F.naddr(30023)), "Article")
        XCTAssertEqual(MessagePreview.text(F.note()), "Post")
        XCTAssertEqual(MessagePreview.text("Read this: \(F.naddr(30023)).", names: names), "Read this: Article.")
        XCTAssertEqual(MessagePreview.text("ask \(F.npub(F.alice))", names: names), "ask @Alice")
        XCTAssertEqual(MessagePreview.text("https://x.example/a.jpg"), "Photo")
        XCTAssertEqual(MessagePreview.text("https://x.example/a.mp4"), "Video")
        XCTAssertEqual(MessagePreview.text("look\nhttps://x.example/a.jpg"), "look")
        XCTAssertEqual(MessagePreview.text("nostr:\(F.nevent()) yes", replyTo: F.postID), "yes")
        XCTAssertEqual(MessagePreview.text("nostr:\(F.nevent())", replyTo: F.postID), "Post")
        XCTAssertEqual(GroupReply.preview("nostr:" + F.naddr(30311)), "Live stream")
        XCTAssertEqual(DMReply.preview(F.nevent()), "Post")
        for code in [F.naddr(30023), F.nevent(), F.note(), F.npub(F.alice), F.nprofile(F.bob)] {
            for text in [code, "nostr:" + code] {
                let shown = NotificationPolicy.dmNotificationText(MessagePreview.text(text), showsText: true)
                XCTAssertFalse(shown.isEmpty, text)
                XCTAssertFalse(shown.contains(code), text)
            }
        }
    }
}
