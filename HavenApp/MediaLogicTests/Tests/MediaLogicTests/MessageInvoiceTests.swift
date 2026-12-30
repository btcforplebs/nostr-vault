import SwiftUI
import XCTest
@testable import MediaLogic

/// A Lightning invoice in a message: found, shown at one height, and with a
/// Pay button only where it can be paid.
@MainActor
final class MessageInvoiceTests: XCTestCase {
    /// 2,100 sats, for a coffee (NoteInvoicesTests).
    static let coffee = "lnbc21u1p50l9cqpp5qqqsyqcyq5rqwzqfpg9scrgwpugpzysnzs23v9ccrydpk8qarc0sdq6gdhkven9v5sxvmmjypxx7em9dcxqrrssqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqsz8ap9"
    static let tipJar = "lnbc1p50l9cqpp5qqqsyqcyq5rqwzqfpg9scrgwpugpzysnzs23v9ccrydpk8qarc0sdqv235hqgr2v9eqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq7aq7d0"
    private var coffee: String { Self.coffee }
    /// The same invoice for the three test networks.
    static let tests = [
        "lntb21u1p50l9cqpp5qqqsyqcyq5rqwzqfpg9scrgwpugpzysnzs23v9ccrydpk8qarc0sdq6gdhkven9v5sxvmmjypxx7em9dcxqrrssqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq42292",
        "lntbs21u1p50l9cqpp5qqqsyqcyq5rqwzqfpg9scrgwpugpzysnzs23v9ccrydpk8qarc0sdq6gdhkven9v5sxvmmjypxx7em9dcxqrrssqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqa74mj6",
        "lnbcrt21u1p50l9cqpp5qqqsyqcyq5rqwzqfpg9scrgwpugpzysnzs23v9ccrydpk8qarc0sdq6gdhkven9v5sxvmmjypxx7em9dcxqrrssqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq2lznxq",
    ]

    private func invoices(_ text: String) -> [String] {
        MessageLinks.split(text).items.compactMap { if case .invoice(let m) = $0 { return m.invoice } else { return nil } }
    }

    func testAnInvoiceLeavesTheWords() {
        for text in [coffee, "lightning:" + coffee, "LIGHTNING:" + coffee.uppercased(), "lightning://" + coffee, "(" + coffee + ")"] {
            XCTAssertEqual(invoices(text), [coffee], text)
            XCTAssertTrue(MessageLinks.mayHoldCode(text))
        }
        let parsed = MessageLinks.split("pay \(coffee). thanks \(coffee.uppercased())")
        XCTAssertEqual(parsed.text, "pay thanks")
        XCTAssertEqual(parsed.items.count, 1, "the same one twice is one card")
        XCTAssertEqual(MessagePreview.text(coffee), "Lightning invoice")
        XCTAssertEqual(MessagePreview.text("pay lightning:\(coffee) now"), "pay Lightning invoice now")
        XCTAssertEqual(MessagePreview.text(Self.tipJar), "Lightning invoice", "one with no amount")
    }

    func testWhatIsNotAnInvoiceStaysText() {
        for text in ["lnbc21u1pvjluez is short", "x" + coffee, "a walnut", "https://a.example/pay?lightning=" + coffee] {
            XCTAssertEqual(MessageLinks.split(text).text, text)
            XCTAssertEqual(invoices(text), [])
        }
    }

    func testItSharesTheTenPlacesUnderAMessage() {
        let notes = (0..<10).map { "nostr:" + MessageLinkFixtures.note(String(format: "%064x", $0)) }.joined(separator: " ")
        let parsed = MessageLinks.split(notes + " " + coffee)
        XCTAssertEqual(parsed.items.count, 10)
        XCTAssertEqual(parsed.text, "Lightning invoice")
    }

    private let full = MessageInvoice(amount: "2,100 sats", status: "Expires in 40 min", memo: "Coffee", note: "Connect a wallet",
                                      pay: "Pay", payEnabled: true)

    func testWhenPayIsThere() {
        XCTAssertEqual(full.shown(canPay: true, inFlight: false), full)
        var expired = full
        expired.expired = true
        expired.status = "Expired"
        XCTAssertNil(expired.shown(canPay: true, inFlight: false).pay)
        XCTAssertFalse(expired.shown(canPay: true, inFlight: false).payEnabled)
        XCTAssertEqual(expired.shown(canPay: true, inFlight: false).status, "Expired")
        XCTAssertNotNil(expired.shown(canPay: true, inFlight: true).pay, "it lapsed while a payment was under way")
        // A request: the amount and Copy.
        let request = full.shown(canPay: false, inFlight: false)
        XCTAssertEqual(request, MessageInvoice(amount: "2,100 sats", status: ""))
        XCTAssertNil(expired.shown(canPay: false, inFlight: true).pay)
        XCTAssertEqual(expired.shown(canPay: false, inFlight: false).status, "Expired")
    }

    /// Its coins aren't money: it says so, and can't be paid.
    func testATestInvoiceSaysSo() throws {
        for invoice in Self.tests {
            let match = try XCTUnwrap(NoteInvoices.find(in: invoice).first, invoice)
            XCTAssertTrue(match.isTest, invoice)
            XCTAssertEqual(MessageInvoice.title(isTest: match.isTest), "Test Lightning invoice")
            XCTAssertEqual(MessagePreview.text(invoice), "Lightning invoice")
        }
        XCTAssertFalse(try XCTUnwrap(NoteInvoices.find(in: coffee).first).isTest)
        XCTAssertEqual(MessageInvoice.title(isTest: false), "Lightning invoice")
        XCTAssertTrue(try source("HavenApp/Views/DM/MessageLinkItem.swift").contains("canPay: canPay && !match.isTest)"))
        XCTAssertTrue(try source("HavenApp/Views/Components/LightningInvoiceCard.swift").contains("title: MessageInvoice.title(isTest: match.isTest)"))
    }

    func testTheCardIsOneHeight() {
        let long = String(repeating: "Several words that wrap ", count: 20)
        for scale in [0.85, 1, 1.4] as [CGFloat] {
            func height(_ invoice: MessageInvoice, copied: Bool = false) -> CGFloat {
                NSHostingController(rootView: MessageInvoiceFace(invoice: invoice, copied: copied, gold: .orange,
                                                                 font: { .system(size: $0 * scale, weight: $1) }, onPay: {}, onCopy: {}))
                    .sizeThatFits(in: CGSize(width: 220, height: 5000)).height
            }
            let first = height(full)
            XCTAssertGreaterThan(first, 100)
            for memo in [nil, "Coffee", long, "a\nb\nc\nd"] {
                for note in [nil, "Not paid", long] {
                    for state in 0..<8 {
                        let invoice = MessageInvoice(amount: state < 4 ? "1 sat" : "2,100,000,000,000 sats", status: note ?? "", memo: memo, note: note,
                                                     expired: state % 2 == 1, failed: state % 4 > 1, pay: state % 3 == 0 ? nil : "Paying…",
                                                     payEnabled: state % 3 == 1)
                        XCTAssertEqual(height(invoice, copied: state == 5), first, "x\(scale) \(state)")
                    }
                }
            }
        }
    }

    /// The whole warning is there in the narrowest bubble and at the largest text size, and
    /// the card is as tall as any other wherever that is enough.
    func testMayAlreadyBePaidIsSaidInFull() {
        for scale in [0.8, 1, 1.3, 1.6] as [CGFloat] {
            func fit<V: View>(_ view: V, _ width: CGFloat) -> CGFloat {
                NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: 5000)).height
            }
            func height(_ invoice: MessageInvoice, _ width: CGFloat) -> CGFloat {
                fit(MessageInvoiceFace(invoice: invoice, copied: false, gold: .orange, font: { .system(size: $0 * scale, weight: $1) },
                                       onPay: {}, onCopy: {}), width)
            }
            var unclear = full
            unclear.amount = "1 sat"
            unclear.unclear = true
            unclear.note = InvoiceCardPay.unclearWords
            unclear = unclear.shown(canPay: true, inFlight: false)
            XCTAssertNil(unclear.pay)
            var none = unclear
            none.note = ""
            for width in [140, 184, 220, 300] as [CGFloat] {
                let words = fit(Text(InvoiceCardPay.unclearWords).font(.system(size: 13 * scale)).fixedSize(horizontal: false, vertical: true), width)
                let top = fit(VStack(alignment: .leading, spacing: CardShape.messageInvoice.spacing) {
                    Text("A").font(.system(size: 11 * scale, weight: .semibold))
                    Text("1").font(.system(size: 20 * scale, weight: .bold))
                }, width) + CardShape.messageInvoice.spacing
                let buttons = fit(Text("Copy").font(.system(size: 14 * scale, weight: .semibold)).frame(minHeight: 36), width) + 8
                XCTAssertEqual(height(unclear, width), max(height(full, width), top + words + buttons), accuracy: 1.5, "x\(scale) \(width)")
            }
            XCTAssertEqual(height(none, 220), height(full, 220))
        }
    }

    // MARK: - Source

    private func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    /// One payment, in the feed's card, behind the feed's question.
    func testThereIsOneWayToPay() throws {
        let card = try source("HavenApp/Views/Components/LightningInvoiceCard.swift")
        XCTAssertEqual(card.components(separatedBy: "ZapPayer.pay(").count - 1, 1)
        XCTAssertEqual(card.components(separatedBy: "{ pay() }").count - 1, 1, "only the question's Pay button")
        XCTAssertTrue(card.contains("confirming && canPay"))
        for path in ["HavenApp/Views/DM/MessageInvoiceFace.swift", "HavenApp/Views/DM/MessageLinkItem.swift"] {
            for pays in ["ZapPayer", "NWCService", "CashuWallet"] { XCTAssertFalse(try source(path).contains(pays), path) }
        }
    }

    func testARequestCannotPay() throws {
        XCTAssertTrue(try source("HavenApp/Views/DM/MessageBubbleView.swift").contains("canPay: !mediaWaits)"))
        XCTAssertTrue(try source("HavenApp/Views/DM/MessageLinkItem.swift").contains("inMessage: true, canPay: canPay && "))
        XCTAssertTrue(try source("HavenApp/Views/Groups/GroupBubble.swift").contains("canPay: true)"))
    }
}
