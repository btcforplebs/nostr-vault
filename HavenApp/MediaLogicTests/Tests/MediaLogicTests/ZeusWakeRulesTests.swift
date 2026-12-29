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

    /// A refusal of the second copy says nothing about the first.
    func testARefusalIsFinalOnlyWhileOneCopyIsOut() {
        XCTAssertTrue(ZeusWakeRules.refusalIsFinal(copiesSent: 0))
        XCTAssertTrue(ZeusWakeRules.refusalIsFinal(copiesSent: 1))
        XCTAssertFalse(ZeusWakeRules.refusalIsFinal(copiesSent: 2))
        XCTAssertFalse(ZeusWakeRules.refusalIsFinal(copiesSent: 3), "back from Zeus twice")
        XCTAssertEqual(ZeusWakeRules.refusalHold, 10, "same as Android")
    }

    /// The wallet's refusal and the door's both go through that rule, and count the copies sent.
    func testEveryRefusalAsksTheRule() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HavenApp")
        let pay = try String(contentsOf: app.appendingPathComponent("Services/NWC/NWCService+PayInvoice.swift"), encoding: .utf8)
        XCTAssertTrue(pay.contains("guard !ZeusWakeRules.refusalIsFinal(copiesSent: copiesSent) else { complete(.failure(error)); return }"))
        XCTAssertTrue(pay.contains("refuse(refused)"), "Zeus's door")
        XCTAssertTrue(pay.contains("refuse(NWCError.walletError("), "the wallet")
        XCTAssertFalse(pay.contains("complete(.failure(refused))"))
        XCTAssertFalse(pay.contains("complete(.failure(NWCError.walletError("))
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
