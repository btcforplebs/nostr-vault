import XCTest
@testable import MediaLogic

/// A Cashu token in a message is a chip with Copy, and nothing else happens to it.
final class MessageCashuTests: XCTestCase {
    static let token = "cashuBo2FteBtodHRwczovL21pbnQuZXhhbXBsZS5jb20vQml0Y29pbmF1Y3NhdGF0gaJhaUgA2t"
    private var token: String { Self.token }

    private func found(_ text: String) -> [String] {
        MessageLinks.split(text).items.compactMap { if case .cashu(let t) = $0 { return t } else { return nil } }
    }

    func testATokenLeavesTheWords() {
        for text in [token, "cashu:" + token, "CASHU://" + token, "(" + token + ")", "@" + token, "token=" + token, "is/" + token,
                     "“" + token + "”", "\t" + token + "\n"] {
            XCTAssertEqual(found(text), [token], text)
            XCTAssertTrue(MessageLinks.mayHoldCode(text))
            XCTAssertFalse(MessagePreview.text(text).contains("cashuB"), text)
        }
        XCTAssertEqual(found(token + "=="), [token + "=="], "its padding is part of it")
        let parsed = MessageLinks.split("here \(token), and again \(token)")
        XCTAssertEqual(parsed.text, "here and again")
        XCTAssertEqual(parsed.items.count, 1)
        XCTAssertEqual(MessagePreview.text("here \(token)"), "here Cashu token")
        XCTAssertEqual(MessagePreview.text(token), "Cashu token")
        XCTAssertEqual(found("cashuA" + token.dropFirst(6)), ["cashuA" + token.dropFirst(6)])
    }

    func testWhatIsNotATokenStaysText() {
        for text in ["cashu is nice", "cashuBshort", "CASHUB" + token.dropFirst(6), "xcashuB" + token.dropFirst(6), "cashuC" + token.dropFirst(6), "cashu:cashuC" + token.dropFirst(6),
                     "https://wallet.example/?token=" + token, "https://wallet.example/#" + token] {
            XCTAssertEqual(found(text), [], text)
            XCTAssertEqual(MessageLinks.split(text).text, text)
            if !text.hasPrefix("http") { XCTAssertTrue(MessageLinks.attributed(text, names: [:]).runs.allSatisfy { $0.link == nil }, text) }
        }
    }

    func testNothingRedeemsIt() throws {
        let app = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let chip = try String(contentsOf: app.appendingPathComponent("HavenApp/Views/DM/MessageCashuChip.swift"), encoding: .utf8)
        for uses in ["Wallet", "Service", "URL", "redeem(", "receive("] { XCTAssertFalse(chip.contains(uses), uses) }
    }
}
