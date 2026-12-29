import SwiftUI
import XCTest
@testable import MediaLogic

/// What an invoice's card shows, in the feed and in Messages, comes from the
/// app's one record of its payment, not from the card.
@MainActor
final class InvoiceCardPayTests: XCTestCase {
    private struct NoRoute: LocalizedError { var errorDescription: String? { "no route" } }
    private struct NoAnswer: Error {}
    private var file: URL!
    private let coffee = MessageInvoiceTests.coffee

    override func setUp() {
        file = FileManager.default.temporaryDirectory.appendingPathComponent("invoice-card-\(UUID().uuidString).json")
    }

    override func tearDown() { try? FileManager.default.removeItem(at: file) }

    /// A card built now, as a row scrolled back or a page reopened builds one.
    private func card(_ payments: InvoicePayments, wallet: Bool = true, expired: Bool = false) -> InvoiceCardPay {
        InvoiceCardPay(state: payments.state(of: coffee), failure: payments.failure(of: coffee), hasWallet: wallet, expired: expired)
    }

    private func pay(_ payments: InvoicePayments, _ error: Error? = nil, during: () -> Void = {}) async {
        try? await payments.run(coffee, unclear: { $0 is NoAnswer }) { during(); if let error { throw error } }
    }

    func testEveryNewCardShowsAPaymentUnderWayThenPaid() async {
        let payments = InvoicePayments(file: file)
        XCTAssertEqual(card(payments).label, "Pay")
        XCTAssertTrue(card(payments).canPayNow)
        await pay(payments) {
            for _ in 0..<2 {
                let shown = self.card(payments)
                XCTAssertEqual(shown.label, "Paying…")
                XCTAssertFalse(shown.canPayNow)
            }
        }
        for expired in [false, true] {
            let shown = card(payments, expired: expired)
            XCTAssertEqual(shown.label, "Paid")
            XCTAssertFalse(shown.canPayNow)
            XCTAssertFalse(shown.lapsed, "a paid invoice isn't crossed out")
            XCTAssertNil(shown.note)
        }
    }

    func testUnclearHasNoPayButtonAndSaysWhatToDo() async {
        let payments = InvoicePayments(file: file)
        await pay(payments, NoAnswer())
        for expired in [false, true] {
            for wallet in [false, true] {
                let shown = card(payments, wallet: wallet, expired: expired)
                XCTAssertNil(shown.label)
                XCTAssertFalse(shown.canPayNow)
                XCTAssertFalse(shown.failed)
                XCTAssertFalse(shown.lapsed)
                XCTAssertEqual(shown.note, "This may already be paid. Check your wallet's history. If it isn't there, ask for a new invoice.")
            }
        }
    }

    func testAPaymentCutShortByARestartIsUnclear() async {
        let payments = InvoicePayments(file: file)
        let url = file!
        await pay(payments) { XCTAssertTrue(self.card(InvoicePayments(file: url)).unclear) }
    }

    func testADefiniteFailureSaysWhyAndCanBeTriedAgain() async {
        let payments = InvoicePayments(file: file)
        await pay(payments, NoRoute())
        let shown = card(payments)
        XCTAssertEqual(shown.label, "Try again")
        XCTAssertTrue(shown.canPayNow)
        XCTAssertTrue(shown.failed)
        XCTAssertEqual(shown.note, "no route")
        await pay(payments) { XCTAssertNil(payments.failure(of: self.coffee), "gone once it is tried again") }
        XCTAssertEqual(card(payments).label, "Paid")
        XCTAssertNil(card(payments).note)
    }

    /// Nothing was sent because it couldn't be written down: that is said, and Pay stays.
    func testAPaymentThatCouldNotBeSavedSaysSo() async throws {
        let blocked = file.appendingPathComponent("under-a-file.json")
        try Data().write(to: file)
        let payments = InvoicePayments(file: blocked)
        await pay(payments) { XCTFail("sent") }
        XCTAssertEqual(card(payments).note, InvoicePayRefusal.notSaved.errorDescription)
        XCTAssertTrue(card(payments).canPayNow)
    }

    func testNoWalletAndNoAmount() {
        XCTAssertEqual(InvoiceCardPay(state: nil, failure: nil, hasWallet: false, expired: false).note,
                       "Connect a wallet in the Wallet tab to pay invoices here.")
        XCTAssertFalse(InvoiceCardPay(state: nil, failure: nil, hasWallet: false, expired: false).canPayNow)
        XCTAssertNotNil(InvoiceCardPay(state: nil, failure: nil, hasWallet: true, expired: false, noAmount: true).note)
        let expired = InvoiceCardPay(state: nil, failure: nil, hasWallet: true, expired: true)
        XCTAssertEqual(expired.label, "Expired")
        XCTAssertFalse(expired.canPayNow)
        XCTAssertTrue(expired.lapsed)
    }

    // MARK: - Messages

    private let unclear = MessageInvoice(amount: "2,100 sats", status: "", memo: "Coffee", note: InvoiceCardPay.unclearWords,
                                         unclear: true, pay: "Pay", payEnabled: true)

    func testAMessageNeverOffersPayWhenUnclear() {
        XCTAssertNil(unclear.shown(canPay: true, inFlight: false).pay)
        XCTAssertFalse(unclear.shown(canPay: true, inFlight: false).payEnabled)
        XCTAssertEqual(unclear.shown(canPay: true, inFlight: false).note, InvoiceCardPay.unclearWords)
        // A request not accepted yet: the amount and Copy, whatever the payment did.
        XCTAssertEqual(unclear.shown(canPay: false, inFlight: false), MessageInvoice(amount: "2,100 sats", status: ""))
    }

    // MARK: - Source

    /// The card keeps no payment state of its own, for either look.
    func testTheCardReadsTheRecord() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let card = try String(contentsOf: root.appendingPathComponent("HavenApp/Views/Components/LightningInvoiceCard.swift"), encoding: .utf8)
        XCTAssertTrue(card.contains("@ObservedObject private var payments = InvoicePayments.shared"))
        XCTAssertTrue(card.contains("payments.state(of: match.invoice)"))
        XCTAssertFalse(card.contains("PayState"))
        XCTAssertEqual(card.components(separatedBy: "@State ").count - 1, 2, "only the question and Copied")
    }
}
