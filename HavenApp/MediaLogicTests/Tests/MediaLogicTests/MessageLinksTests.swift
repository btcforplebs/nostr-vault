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
            for text in ["nostr:" + code, "NOSTR:" + code, "@nostr:" + code, "nostr:" + code.uppercased(), "nostr:\(code).", "nostr:\(code),",
                         "https://nostrvault.app/thread/" + code, "https://www.nostrvault.app/thread/\(code)?x=1", "nostr://" + code] {
                let split = MessageLinks.split(text)
                XCTAssertEqual(split.cards.count, 1, text)
                XCTAssertEqual(split.text, "", text)
            }
        }
    }

    /// Logen 2026-12-30: a code without `nostr:` is a short link in the words.
    func testACodeWithoutNostrIsALinkAndNoCard() throws {
        for code in [F.naddr(30023), F.naddr(39000), F.nevent(), F.note()] {
            for text in [code, "@" + code, code.uppercased(), code + ".", "read \(code) now", "(\(code))"] {
                let split = MessageLinks.split(text)
                XCTAssertTrue(split.items.isEmpty, text)
                XCTAssertEqual(split.text, text)
                XCTAssertTrue(MessageLinks.names(in: text) { _ in "Alice" }.isEmpty, "its author isn't looked up")
                let shown = MessageLinks.attributed(text, names: [:])
                XCTAssertTrue(String(shown.characters).contains(PlainPostLinks.label(code)), text)
                XCTAssertFalse(String(shown.characters).lowercased().contains(code), text)
                let links = shown.runs.compactMap(\.link)
                XCTAssertEqual(links.count, 1, text)
                XCTAssertEqual(MessageLinks.post(from: try XCTUnwrap(links.first))?.bech32, code)
            }
        }
        XCTAssertNil(MessageLinks.post(from: try XCTUnwrap(URL(string: "nostr:" + F.npub(F.alice)))))
        XCTAssertNil(MessageLinks.post(from: try XCTUnwrap(URL(string: "https://nostrvault.app/thread/" + F.note()))))
        let both = MessageLinks.split("\(F.note()) and nostr:\(F.naddr(30023))")
        XCTAssertEqual(both.cards.map(\.label), ["Article"])
        XCTAssertEqual(both.text, F.note() + " and")
    }

    func testTheCodeLeavesTheWords() {
        let a = F.naddr(30023), n = F.note()
        XCTAssertEqual(MessageLinks.split("Read this nostr:\(a), then nostr:\(n). Bye").text, "Read this then Bye")
        XCTAssertEqual(MessageLinks.split("Look:\nnostr:\(a)\nnice").text, "Look:\nnice")
        XCTAssertEqual(MessageLinks.split("two  spaces\nkept nostr:\(n)").text, "two  spaces\nkept")
        XCTAssertEqual(MessageLinks.split("no link here  ").text, "no link here  ")
    }

    func testOneSpaceIsLeftWhereACardWas() {
        let n = "nostr:" + F.note(), a = "nostr:" + F.naddr(30023)
        let cases: [(String, String)] = [("a \(n) b", "a b"), ("a  \t\(n)\t b", "a b"), ("a \(n) \(a) b", "a b"), ("(\(n)) b", "() b"),
                             ("a\n\(n) \(a)\nb", "a\nb"), ("\(n) a \(a)", "a"), ("a \(n)", "a"), ("a (\(n) b", "a ( b")]
        for (text, want) in cases {
            XCTAssertEqual(MessageLinks.split(text).text, want, text)
        }
    }

    func testPunctuationAroundALink() {
        for (word, want) in [("(https://a.b/c).", "https://a.b/c"), ("<[x]>,", "x"), ("...", ""), ("", ""), ("a", "a"), ("((", "")] {
            XCTAssertEqual(DMAttachment.trimmedLink(word), want, word)
        }
        for (text, want) in [("(https://a.b/c)", "https://a.b/c"), ("https://a.b/Foo_(bar)).", "https://a.b/Foo_(bar)"),
                             ("https://a.b/x[1]].", "https://a.b/x[1]"), ("https://a.b/x)].)", "https://a.b/x"), ("https://a.b/(x", "https://a.b/(x")] {
            XCTAssertEqual(ProfileBioLinks.links(in: text).map { String(text[$0.range]) }, [want], text)
        }
    }

    /// A long message of any shape is read in a moment: this runs while it is drawn.
    func testLongMessagesAreReadQuickly() {
        func run(_ s: String) -> String { String(repeating: s, count: 32_000 / s.utf8.count) }
        let code = F.nevent(), page = "https://a.example/"
        let ids = (0..<400).map { String(format: "%064x", $0) }
        var texts: [String] = ["nevent1" + run("q")]
        let shapes: [String] = [" ", "\t", "\n", ".", ")", "]", "(", "@", "nostr:", "note1 ", "https://", page + " ", "e\u{301}", "#nv-dm=", page + "#nv-dm=e30 "]
        for shape in shapes {
            let long = run(shape)
            texts += [long, "\(code)\(long)x", "\(long)\(code)", "\(page)\(long) \(code)", "\(page)?\(long)"]
        }
        texts.append(ids.map { F.note($0) }.joined(separator: " "))
        texts.append(ids.map { F.npub($0) }.joined(separator: " "))
        texts.append(ids.map { "\(page)\($0).jpg" }.joined(separator: " "))
        texts.append(ids.map { "\(F.note($0)) http://a.co b.co/x \(F.npub($0))" }.joined(separator: " "))
        let bill = MessageInvoiceTests.coffee
        texts += [run("lnbc1 "), "lnbc1" + run("q"), "lnbc" + run("1"), run("lightning:"), run(bill + " "), run(bill + ","), "lnbc1" + run("q") + "b",
                  run("cashu:"), "cashuB" + run("a"), run(MessageCashuTests.token + " "), run("cashuB"),
                  run("https://a.example/a.mp3 "), run(".mp3"), run(page + "#nv-dm=e30, "), "https://a.example/" + run("a") + ".mp3"]
        for text in texts {
            let start = Date()
            _ = DMAttachment.split(text, withVideos: true)
            _ = MessageLinks.split(text)
            _ = MessageLinks.attributed(text, names: MessageLinks.names(in: text) { _ in nil })
            _ = MessagePreview.text(text, replyTo: F.postID)
            XCTAssertLessThan(Date().timeIntervalSince(start), 1.5, String(text.prefix(12)) + "…" + String(text.suffix(8)))
        }
    }

    func testOneLineOfALongMessageIsItsStart() {
        let long = String(repeating: "word ", count: 780)
        XCTAssertEqual(MessagePreview.text(long + F.nevent() + " more"), String(long.dropLast()), "a code isn't cut in half")
        XCTAssertEqual(MessagePreview.text(String(repeating: "a", count: 9_000)).count, MessagePreview.maxLength)
        XCTAssertEqual(MessagePreview.text(String(repeating: " ", count: 9_000) + F.note()), "Post", "leading space doesn't count")
        XCTAssertEqual(MessagePreview.text("https://a.example/p.jpg" + String(repeating: "\n", count: 9_000)), "Photo")
    }

    /// However long its address, a locked file reads as what it is.
    func testALongFileLinkInOneLine() {
        let key = String(repeating: "ab", count: 32)
        let start = "word ".padding(toLength: 1_000, withPad: "word ", startingAt: 0)
        for (mime, word) in [("image/jpeg", "Photo"), ("video/mp4", "Video"), ("application/pdf", "File"), ("", "File")] {
            for length in [100, 3_600, 3_700, 3_800, 3_900, 3_970, 4_000, 9_000] {
                let page = URL(string: "https://a.example/" + String(repeating: "a", count: length))!
                let link = DMFile.link(DMFile.Sealed(url: page, key: key, nonce: String(repeating: "cd", count: 12), x: nil, ox: nil, mime: mime))
                XCTAssertNotNil(DMFile.parseLink(link))
                XCTAssertEqual(MessagePreview.text(link), word, "\(mime) \(length)")
                for text in [link + " " + link, "hello " + link, "hello\n" + link + "\nbye", start + link] where text.utf8.count > MessagePreview.maxLength {
                    let line = MessagePreview.text(text)
                    XCTAssertTrue(line.contains(word), "\(mime) \(length)")
                    XCTAssertFalse(line.contains("https") || line.contains("nv-dm"), "\(mime) \(length)")
                }
            }
        }
    }

    func testOnlyTheFirstLinksOfAMessageOpen() {
        func opens(_ text: String) -> Int { MessageLinks.attributed(text, names: [:]).runs.filter { $0.link != nil }.count }
        let page = (0..<300).map { "https://a.example/\($0) and" }.joined(separator: " ")
        let people = (0..<300).map { F.npub(String(format: "%064x", $0)) + " and" }.joined(separator: " ")
        XCTAssertEqual(opens(page), 200)
        XCTAssertEqual(opens(people), 200)
        XCTAssertEqual(opens(page + " " + people), 200)
        XCTAssertEqual(opens("https://a.example/1 and " + F.npub(F.alice)), 2)
        XCTAssertTrue(String(MessageLinks.attributed(page, names: [:]).characters) == page, "the words stay")
    }

    /// Search reads every message on each letter typed.
    func testMessagesWithoutACodeAreSkippedQuickly() {
        let messages = (0..<20_000).map { "hello there, this is message number \($0), a normal line of chat" }
        let start = Date()
        for text in messages { _ = MessageLinks.readable(text, names: MessageLinks.names(in: text) { _ in nil }) }
        let time = Date().timeIntervalSince(start)
        print("20,000 messages: \(Int(time * 1000)) ms")
        XCTAssertLessThan(time, 0.6)
        for code in [F.npub(F.alice), F.nprofile(F.bob), F.note(), F.nevent(), F.naddr(30023)] {
            XCTAssertTrue(MessageLinks.mayHoldCode("x " + code) && MessageLinks.mayHoldCode(code.uppercased()))
        }
    }

    func testLabels() {
        let want: [Int: String] = [30023: "Article", 30024: "Article", 30311: "Live stream", 36787: "Song", 31337: "Song",
                                   30054: "Podcast", 30000: "List", 30007: "List", 30015: "List", 30030: "List", 34139: "List",
                                   39089: "List", 39092: "List", 30018: "Listing", 30020: "Listing", 30402: "Listing",
                                   30403: "Listing", 39000: "Group", 34235: "Post", 31234: "Nostr link", 30008: "Nostr link"]
        for (kind, label) in want {
            XCTAssertEqual(MessageLinks.split("nostr:" + F.naddr(kind)).cards.first?.label, label, "\(kind)")
        }
        for kind in [1, 6, 16, 20, 21, 22, 1068, 1111, 1222, 9802, 34235, 34236] {
            XCTAssertEqual(MessageLinks.split("nostr:" + F.nevent(kind: kind)).cards.first?.label, "Post", "\(kind)")
        }
        XCTAssertEqual(MessageLinks.split("nostr:" + F.note()).cards.first?.label, "Post")
        XCTAssertEqual(MessageLinks.split("nostr:" + F.nevent()).cards.first?.label, "Post")
        XCTAssertEqual(MessageLinks.split("nostr:" + F.nevent(kind: 7)).cards.first?.label, "Nostr link")
    }

    func testTheSamePostIsOneCardAndTenIsTheMost() {
        let same = MessageLinks.split("nostr:\(F.note()) and nostr:\(F.nevent(kind: 1))")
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

    /// An encrypted file that doesn't say what it is reads "File" and is never
    /// taken for a photo, even with a photo's name.
    func testAnEncryptedFileWithNoTypeIsAFile() throws {
        let enc = try DMFile.encrypt(Data("x".utf8))
        for type in [[], [["file-type", ""]], [["file-type", "nonsense"]]] as [[[String]]] {
            let tags = DMFile.tags(enc, mime: "image/jpeg").filter { $0[0] != "file-type" } + type
            let link = try XCTUnwrap(DMFile.messageContent(kind: 15, content: "https://x.example/a.jpg", tags: tags))
            let sealed = try XCTUnwrap(DMFile.parseLink(link))
            XCTAssertFalse(sealed.isImage || sealed.isVideo)
            XCTAssertEqual(MessagePreview.text(link), "File")
            XCTAssertEqual(DMReply.preview(link), "File")
        }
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
