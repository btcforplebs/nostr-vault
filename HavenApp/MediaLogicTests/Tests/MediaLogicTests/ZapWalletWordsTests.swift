import XCTest
@testable import MediaLogic

final class ZapWalletWordsTests: XCTestCase {
    /// What Zeus 13.2.6 sent LogePhone on 2026-12-31 when its Cashu mint said 429.
    private let zeus429 = #"Http transport error Some(429): {"detail":"Rate limit exceeded."}"#

    func testZeusRateLimitReadsPlain() {
        XCTAssertEqual(ZapWalletWords.line(app: .zeus, message: zeus429), "Zeus said: Rate limit exceeded")
    }

    func testCodeInFrontIsDropped() {
        XCTAssertEqual(ZapWalletWords.short("INVALID_INVOICE: " + zeus429), "Rate limit exceeded")
        XCTAssertEqual(ZapWalletWords.short("INTERNAL: payment in progress"), "payment in progress")
    }

    func testOtherWalletHasNoName() {
        XCTAssertEqual(ZapWalletWords.line(app: .other, message: "Timed out."), "Your wallet said: Timed out")
        XCTAssertEqual(ZapWalletWords.line(app: .minibits, message: "busy"), "Minibits said: busy")
    }

    func testJsonMessageAndErrorKeys() {
        XCTAssertEqual(ZapWalletWords.short(#"oops {"message":"mint offline"}"#), "mint offline")
        XCTAssertEqual(ZapWalletWords.short(#"{"error":"no route"}"#), "no route")
        // JSON without a readable key keeps the whole text.
        XCTAssertEqual(ZapWalletWords.short(#"bad {"code":7}"#), #"bad {"code":7}"#)
    }

    func testEmptyMessageGivesNoLine() {
        XCTAssertNil(ZapWalletWords.line(app: .zeus, message: "  \n"))
        XCTAssertNil(ZapWalletWords.line(app: .zeus, message: "..."))
    }

    func testLongMessageIsCut() {
        let words = ZapWalletWords.short(String(repeating: "word ", count: 40))
        XCTAssertLessThanOrEqual(words.count, ZapWalletWords.maxLength)
        XCTAssertTrue(words.hasSuffix("…"))
    }

    func testSentenceWithColonKeepsItsStart() {
        XCTAssertEqual(ZapWalletWords.short("Mint said: slow down"), "Mint said: slow down")
    }

    func testPillWaitIsAMinute() {
        XCTAssertEqual(ZapWalletWords.pillWait, 60)
    }
}
