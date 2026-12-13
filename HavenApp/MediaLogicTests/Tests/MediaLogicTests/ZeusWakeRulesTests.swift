import XCTest
@testable import MediaLogic

/// "Open Zeus" for a zap Zeus never saw because it was closed (Logen 2026-12-13).
final class ZeusWakeRulesTests: XCTestCase {
    func testOnlyZeusLinksGetThePill() {
        XCTAssertTrue(ZeusWakeRules.offers(app: .zeus))
        XCTAssertFalse(ZeusWakeRules.offers(app: .minibits), "Minibits has its own push wake")
        XCTAssertFalse(ZeusWakeRules.offers(app: .other))
    }

    func testOfferedAfterFiveSecondsAndWellBeforeTheReplyWaitEnds() {
        XCTAssertEqual(ZeusWakeRules.offerAfter, 5)
        XCTAssertLessThan(ZeusWakeRules.offerAfter, ZapWait.reply)
    }

    /// Never a double payment: only an unanswered request that went out is sent again.
    func testResendsOnlyWhenSentAndUnanswered() {
        XCTAssertTrue(ZeusWakeRules.resendsOnReturn(sent: true, answered: false))
        XCTAssertFalse(ZeusWakeRules.resendsOnReturn(sent: true, answered: true), "Zeus answered: paid or refused")
        XCTAssertFalse(ZeusWakeRules.resendsOnReturn(sent: false, answered: false), "the first connect sends it")
    }

    func testBeingAwayHoldsTheWait() {
        XCTAssertFalse(ZeusWakeRules.waitEnds(away: true))
        XCTAssertTrue(ZeusWakeRules.waitEnds(away: false))
        XCTAssertFalse(ZeusWakeRules.waitEnds(away: true, waited: 599))
        XCTAssertTrue(ZeusWakeRules.waitEnds(away: true, waited: 600), "never held past the receipt wait")
    }

    /// Android (Tao) shows the same words.
    func testWordsMatchAndroid() {
        XCTAssertEqual(ZeusWakeRules.waitingText, "Waiting for Zeus\u{2026}")
        XCTAssertEqual(ZeusWakeRules.openTitle, "Open Zeus")
        XCTAssertEqual(ZeusWakeRules.openURL, "zeusln:")
        XCTAssertNotNil(URL(string: ZeusWakeRules.openURL))
    }
}
