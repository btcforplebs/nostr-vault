import XCTest
@testable import MediaLogic

/// A locked file's link reads as the file however it was typed: its key is
/// never words in the chat, in one line of text or in what Copy takes.
final class MessageFileLinkTests: XCTestCase {
    private let key = String(repeating: "ab", count: 32)

    private func link(_ mime: String, _ name: String = "one") -> String {
        DMFile.link(DMFile.Sealed(url: URL(string: "https://a.example/\(name)")!, key: key,
                                  nonce: String(repeating: "cd", count: 12), x: nil, ox: nil, mime: mime))
    }

    private func hidesKey(_ text: String, _ note: String) {
        XCTAssertFalse(text.contains("nv-dm") || text.contains("eyJ"), note)
    }

    func testAFileLinkIsFoundHoweverItWasTyped() {
        for (mime, word) in [("image/jpeg", "Photo"), ("video/mp4", "Video"), ("application/pdf", "File")] {
            let l = link(mime)
            for text in [l, "(\(l))", "<\(l)>", "[\(l)].", "\"\(l)\"", "\(l).", "\(l),", "\(l)!", "\t\(l)", "\(l)\t", "\u{A0}\(l)\u{A0}", "\(l)\r\n"] {
                let parts = DMAttachment.split(text, withVideos: true)
                XCTAssertEqual((parts.images + parts.videos).map(\.absoluteString), [l], text)
                XCTAssertEqual(parts.text, "", text)
                XCTAssertEqual(MessagePreview.text(text), word, text)
                XCTAssertEqual(DMFile.displayText(text).trimmingCharacters(in: .whitespacesAndNewlines), word, text)
            }
            for (text, left) in [("see (\(l)) ok", "see ok"), ("see\t\(l)\tok", "see\t ok"), ("look:\(l)", "look:"), ("a\r\n\(l)", "a"), ("see(\(l)).Next", "see Next")] {
                let parts = DMAttachment.split(text, withVideos: true)
                XCTAssertEqual((parts.images + parts.videos).count, 1, text)
                XCTAssertEqual(parts.text.split(whereSeparator: \.isWhitespace).joined(separator: " "),
                               left.split(whereSeparator: \.isWhitespace).joined(separator: " "), text)
                hidesKey(MessagePreview.text(text), text)
                hidesKey(DMFile.displayText(text), text)
            }
        }
    }

    /// Whatever stands around it, the link is its own piece, ending at its key's last character.
    func testAnythingCanStandAroundIt() {
        let l = link("image/jpeg")
        for (before, after) in [("\"", "\""), ("`", "`"), ("*", "*"), ("**", "**"), (",", ","), ("/", "/"), ("|", "|"), ("…", "…"), ("（", "）"), ("【", "】"),
                                ("「", "」"), ("\u{200B}", "\u{200B}"), ("", "%"), ("", "%20"), ("", "&a=1"), ("", "="), ("", "=="), ("", "?x"), ("nostr:", ""),
                                ("see:", "."), ("https://a.example/b,", ""), ("\u{FEFF}", "\u{2060}")] {
            let text = before + l + after
            let parts = DMAttachment.split(text, withVideos: true)
            XCTAssertEqual(parts.images.map(\.absoluteString), [l], text)
            hidesKey(parts.text, text)
            for shown in [MessagePreview.text(text), DMFile.displayText(text), DMAttachment.copyText(parts)] { hidesKey(shown, text) }
            XCTAssertTrue(DMFile.displayText(text).contains("Photo"), text)
            XCTAssertTrue(DMAttachment.copyText(parts).contains("Photo"), text)
        }
        XCTAssertEqual(DMAttachment.split(l.replacingOccurrences(of: "https", with: "HTTPS")).images.map(\.absoluteString), [l])
    }

    /// Copy takes the words, and a locked file's name in place of its link.
    func testCopyNamesTheFiles() {
        func copied(_ text: String) -> String { DMAttachment.copyText(DMAttachment.split(text, withVideos: true)) }
        XCTAssertEqual(copied(link("image/jpeg")), "Photo")
        XCTAssertEqual(copied("hi \(link("application/pdf")) there"), "hi there\nFile")
        XCTAssertEqual(copied("hi\n\(link("audio/mpeg")) \(link("video/mp4"))"), "hi\nVideo\nAudio")
        XCTAssertEqual(copied("hello"), "hello")
        XCTAssertEqual(copied("hello https://a.example/b.jpg"), "hello", "a plain photo is left out, as before")
    }

    func testTwoLinksTypedTogetherAreBothFound() {
        let parts = DMAttachment.split("(\(link("image/png", "one"))),(\(link("image/png", "two")))")
        XCTAssertEqual(parts.images.count, 2)
        XCTAssertEqual(parts.text, "")
    }

    /// One that can't be opened is still never shown: it may hold most of a key.
    func testALinkThatDoesNotReadSaysFile() {
        let l = link("image/jpeg")
        for text in [l + "x9", String(l.dropLast(9)), l.replacingOccurrences(of: "https", with: "http"), "_\(l)_"] {
            XCTAssertEqual(DMAttachment.split(text).text, text.hasPrefix("_") ? "_ File" : "File", text)
            XCTAssertEqual(MessagePreview.text(text), text.hasPrefix("_") ? "_ File" : "File", text)
        }
    }

    func testOtherTextIsLeftAlone() {
        for text in ["hello\tthere", "(https://a.example/b.html).", "what is #nv-dm= for?", "a\r\nb", ""] {
            XCTAssertEqual(DMFile.displayText(text), text)
            XCTAssertEqual(DMAttachment.split(text).text, text)
        }
        let photos = "a \(link("image/jpeg")) b\n\(link("image/jpeg", "two"))"
        XCTAssertEqual(DMFile.separated(photos), photos)
    }

    /// A group chat has no file tiles: a file pasted there is named in the words.
    func testAGroupNamesALockedFile() {
        let parts = DMAttachment.namingFiles(DMAttachment.split("hi (\(link("image/jpeg"))) https://a.example/b.jpg", withVideos: true))
        XCTAssertEqual(parts.text, "hi\nPhoto")
        XCTAssertEqual(parts.images.map(\.absoluteString), ["https://a.example/b.jpg"])
    }

    func testLongOnesAreReadQuickly() {
        let l = link("image/jpeg")
        for text in [String(repeating: "(\(l))", count: 200), String(repeating: "#nv-dm=", count: 4_600), String(repeating: "\(l),", count: 200),
                     "https://a.example/#nv-dm=" + String(repeating: "e30", count: 11_000), "(" + String(repeating: "https://", count: 4_000) + "#nv-dm=e30"] {
            let start = Date()
            _ = DMAttachment.split(text, withVideos: true)
            _ = MessagePreview.text(text)
            XCTAssertLessThan(Date().timeIntervalSince(start), 1, String(text.prefix(30)))
        }
    }
}
