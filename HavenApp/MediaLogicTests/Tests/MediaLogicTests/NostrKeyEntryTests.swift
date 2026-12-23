import XCTest
@testable import MediaLogic

/// The field sign-in and Settings › Add Account share: what each kind of
/// input resolves to, and the words for the ones that can't be used.
final class NostrKeyEntryTests: XCTestCase {
    // The example pair printed in NIP-19. Never a real account.
    static let secretHex = "67dea2ed018072d675f5415ecfaed7d2597555e202d85b3d65ea4e58d2d92ffa"
    static let publicHex = "7e7e9c42a91bfef19fa929e5fda1b72e0ebc1a4c1141673e2794234d86addf4e"
    static let nsec = "nsec1vl029mgpspedva04g90vltkh6fvh240zqtv9k0t9af8935ke9laqsnlfe5"
    static let npub = "npub10elfcs4fr0l0r8af98jlmgdh9c8tcxjvz9qkw038js35mp4dma8qzvjptg"

    private func entry(_ text: String, password: String = "",
                       action: NostrKeyEntry.Action = .addAccount) -> NostrKeyEntry {
        var e = NostrKeyEntry(action: action, publicKey: { $0 == Self.secretHex ? Self.publicHex : nil })
        e.text = text
        e.password = password
        return e
    }

    private func resolve(_ e: NostrKeyEntry) throws -> NostrKeyEntry.Resolved? {
        try e.resolve(decrypt: { _, password in
            guard password == "right" else { throw NostrKeyEntry.Problem("raw reason") }
            return Self.nsec
        })
    }

    func testNpubIsReadOnly() throws {
        for raw in [Self.npub, " nostr:\(Self.npub)\n", Self.npub.uppercased()] {
            let e = entry(raw)
            XCTAssertTrue(e.canContinue)
            XCTAssertFalse(e.needsPassword)
            XCTAssertEqual(try resolve(e), .readOnly(npub: Self.npub))
        }
    }

    func testNsecNeedsAPasswordAndGivesItsOwnNpub() throws {
        XCTAssertTrue(entry(Self.nsec).needsPassword)
        XCTAssertFalse(entry(Self.nsec).canContinue)
        let e = entry(Self.nsec, password: "pw")
        XCTAssertTrue(e.canContinue)
        XCTAssertEqual(try resolve(e), .key(npub: Self.npub, nsec: Self.nsec, password: "pw"))
    }

    func testEncryptedKeyOpensWithItsPasswordOnly() throws {
        XCTAssertFalse(entry("ncryptsec1qq").canContinue)
        XCTAssertEqual(try resolve(entry("ncryptsec1qq", password: "right")),
                       .key(npub: Self.npub, nsec: Self.nsec, password: "right"))
        XCTAssertThrowsError(try resolve(entry("ncryptsec1qq", password: "wrong"))) {
            XCTAssertEqual($0.localizedDescription, "That password didn't unlock the key.")
        }
    }

    func testNameAndSignerLink() throws {
        XCTAssertEqual(try resolve(entry("Alice@Example.com")), .lookUp(name: "alice@example.com"))
        let link = "bunker://\(Self.publicHex)?relay=wss://relay.example.com&secret=abc"
        XCTAssertEqual(try resolve(entry(" \(link)\n")), .signer(link: link))
    }

    func testUnusableInputSaysWhyAndResolvesToNothing() throws {
        let typo = String(Self.npub.dropLast()) + "q"
        for (raw, title) in [(typo, "That doesn't look complete"),
                             (String(Self.nsec.dropLast(3)), "That doesn't look complete"),
                             (Self.secretHex, "That doesn't look right"),
                             ("hello", "That doesn't look right")] {
            let e = entry(raw, password: "pw")
            XCTAssertEqual(e.modeLine?.title, title, raw)
            XCTAssertEqual(e.modeLine?.tone, .error)
            XCTAssertFalse(e.canContinue)
        }
        XCTAssertNil(entry("").modeLine)
        XCTAssertNil(try resolve(entry(Self.secretHex)))
    }

    func testChangingTheKeyClearsThePassword() {
        var e = entry(Self.nsec, password: "pw")
        e.text = Self.nsec
        XCTAssertEqual(e.password, "pw")
        e.text = "ncryptsec1qq"
        XCTAssertEqual(e.password, "")
    }

    func testHintsNameTheButtonOnThatScreen() {
        XCTAssertTrue(entry("a@b.co", action: .signIn).modeLine!.detail.contains("when you continue"))
        XCTAssertTrue(entry("a@b.co").modeLine!.detail.contains("when you add it"))
    }

    // MARK: name@domain

    private func lookUp(_ name: String, status: Int = 200, body: String) async throws -> (npub: String, asked: String) {
        var asked = ""
        let npub = try await NIP05Lookup.npub(for: name) { url in
            asked = url.absoluteString
            return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        return (npub, asked)
    }

    func testLookupFindsTheNpub() async throws {
        let a = try await lookUp("alice@example.com", body: #"{"names":{"alice":"\#(Self.publicHex)"}}"#)
        XCTAssertEqual(a.npub, Self.npub)
        XCTAssertEqual(a.asked, "https://example.com/.well-known/nostr.json?name=alice")
        let bare = try await lookUp("example.com", body: #"{"names":{"_":"\#(Self.publicHex)"}}"#)
        XCTAssertEqual(bare.npub, Self.npub)
    }

    func testLookupFailuresSayWhy() async {
        for (status, body, start) in [(200, #"{"names":{}}"#, "Couldn't find"), (404, "", "Couldn't find"),
                                      (200, #"{"names":{"alice":"zz"}}"#, "Couldn't find"),
                                      (200, "<html>", "Couldn't reach")] {
            do {
                _ = try await lookUp("alice@example.com", status: status, body: body)
                XCTFail(body)
            } catch { XCTAssertTrue(error.localizedDescription.hasPrefix(start), error.localizedDescription) }
        }
    }
}
