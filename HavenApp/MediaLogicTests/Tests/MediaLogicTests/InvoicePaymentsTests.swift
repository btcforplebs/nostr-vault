import XCTest
@testable import MediaLogic

/// One payment per invoice: its state is shared by every screen and saved before a wallet is asked.
final class InvoicePaymentsTests: XCTestCase {
    private struct Refused: Error {}
    private struct NoAnswer: Error {}
    private actor Wallet {
        private(set) var asked = 0
        func ask() { asked += 1 }
    }

    private var folder: URL!
    private var file: URL { folder.appendingPathComponent("Haven/invoice-payments.json") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("invoice-payments-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    /// 2,500 sats, readable by `Bolt11`: a timestamp, payment hash `hash` (one repeated character), expiry, signature.
    private func invoice(hash: Character = "q", created: Int = Int(Date().timeIntervalSince1970), expiry: Int = 3600,
                         amount: String = "25u") -> String {
        let charset = Array("qpzry9x8gf2tvdw0s3jn54khce6mua7l")
        func words(_ n: Int, _ count: Int) -> String { String((0..<count).reversed().map { charset[(n >> (5 * $0)) & 31] }) }
        return "lnbc\(amount)1" + words(created, 7) + "pp5" + String(repeating: hash, count: 52)
            + "xq" + words(7, 1) + words(expiry, 7) + String(repeating: "q", count: 110)
    }

    private func pay(_ payments: InvoicePayments, _ invoice: String, _ wallet: Wallet, throwing error: Error? = nil) async -> Error? {
        do {
            try await payments.run(invoice, unclear: { $0 is NoAnswer }) {
                await wallet.ask()
                if let error { throw error }
            }
            return nil
        } catch { return error }
    }

    func testTheTestInvoiceReads() {
        let made = invoice(expiry: 7200)
        XCTAssertNotNil(Bolt11.paymentHash(made))
        XCTAssertEqual(Bolt11.details(made).map { $0.expiresAt.timeIntervalSince($0.createdAt) }, 7200)
    }

    func testAPaidInvoiceIsNotSentAgain() async {
        let payments = InvoicePayments(file: file), wallet = Wallet()
        let first = await pay(payments, invoice(), wallet)
        XCTAssertNil(first)
        XCTAssertEqual(payments.state(of: invoice()), .paid)
        let second = await pay(payments, invoice(), wallet)
        XCTAssertEqual(second as? InvoicePayRefusal, .alreadyPaid)
        let asked = await wallet.asked
        XCTAssertEqual(asked, 1)
    }

    func testAnUnclearAnswerIsNotSentAgain() async {
        let payments = InvoicePayments(file: file), wallet = Wallet()
        let first = await pay(payments, invoice(), wallet, throwing: NoAnswer())
        XCTAssertTrue(first is NoAnswer, "the caller still sees the wallet's own error")
        XCTAssertEqual(payments.state(of: invoice()), .unclear)
        let second = await pay(payments, invoice(), wallet)
        XCTAssertEqual(second as? InvoicePayRefusal, .unclear)
        let asked = await wallet.asked
        XCTAssertEqual(asked, 1)
    }

    func testACancelledWaitIsUnclear() async {
        let payments = InvoicePayments(file: file)
        _ = await pay(payments, invoice(), Wallet(), throwing: CancellationError())
        XCTAssertEqual(payments.state(of: invoice()), .unclear)
    }

    func testADefiniteFailureCanBeTriedAgain() async {
        let payments = InvoicePayments(file: file), wallet = Wallet()
        _ = await pay(payments, invoice(), wallet, throwing: Refused())
        XCTAssertNil(payments.state(of: invoice()))
        XCTAssertNil(InvoicePayments(file: file).state(of: invoice()), "also after a restart")
        let second = await pay(payments, invoice(), wallet)
        XCTAssertNil(second)
        let asked = await wallet.asked
        XCTAssertEqual(asked, 2)
    }

    func testManyTapsAtOnceSendOneRequest() async {
        let payments = InvoicePayments(file: file), wallet = Wallet(), invoice = invoice()
        let refused = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<50 {
                group.addTask {
                    do {
                        try await payments.run(invoice, unclear: { _ in false }) {
                            await wallet.ask()
                            try await Task.sleep(nanoseconds: 200_000_000)
                        }
                        return false
                    } catch { return (error as? InvoicePayRefusal)?.isRepeat == true }
                }
            }
            return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        XCTAssertEqual(refused, 49)
        let asked = await wallet.asked
        XCTAssertEqual(asked, 1)
    }

    func testPayingIsOnDiskBeforeTheWalletIsAskedAndReadsUnclearAfterARestart() async throws {
        let payments = InvoicePayments(file: file), file = file, invoice = invoice()
        try await payments.run(invoice, unclear: { _ in false }) {
            XCTAssertEqual(payments.state(of: invoice), .paying)
            XCTAssertEqual(InvoicePayments(file: file).state(of: invoice), .unclear)
            let text = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(text.contains("lnbc"), "the invoice text stays off the disk")
        }
        XCTAssertEqual(InvoicePayments(file: file).state(of: invoice), .paid)
    }

    func testNothingIsSentWhenItCannotBeSaved() async throws {
        // A file where the folder should be.
        try Data().write(to: folder.appendingPathComponent("Haven"))
        let payments = InvoicePayments(file: file), wallet = Wallet()
        let error = await pay(payments, invoice(), wallet)
        XCTAssertEqual(error as? InvoicePayRefusal, .notSaved)
        XCTAssertNil(payments.state(of: invoice()))
        let asked = await wallet.asked
        XCTAssertEqual(asked, 0)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("Haven"))
        let retry = await pay(payments, invoice(), wallet)
        XCTAssertNil(retry, "it can be paid once saving works")
    }

    func testADamagedFileIsSetAside() async throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{".utf8).write(to: file)
        let error = await pay(InvoicePayments(file: file), invoice(), Wallet())
        XCTAssertNil(error)
        XCTAssertEqual(try Data(contentsOf: file.appendingPathExtension("damaged")), Data("{".utf8))
    }

    /// Case and the rest of the invoice don't matter, the payment hash does.
    func testTheSamePaymentHashIsTheSameInvoice() async {
        let payments = InvoicePayments(file: file)
        _ = await pay(payments, invoice(), Wallet())
        XCTAssertEqual(payments.state(of: invoice().uppercased()), .paid)
        XCTAssertEqual(payments.state(of: invoice(amount: "50u")), .paid)
        XCTAssertNil(payments.state(of: invoice(hash: "p")))
    }

    func testAnUnreadableInvoiceIsStillPaidOnce() async {
        let payments = InvoicePayments(file: file), wallet = Wallet()
        XCTAssertNil(Bolt11.paymentHash("lnbc1odd"))
        _ = await pay(payments, "lnbc1odd", wallet)
        let second = await pay(payments, " LNBC1ODD ", wallet)
        XCTAssertEqual(second as? InvoicePayRefusal, .alreadyPaid)
        XCTAssertNil(payments.state(of: "lnbc1other"))
    }

    func testAnUnclearEntryStaysUntilTheInvoiceExpires() {
        let start = Date(timeIntervalSince1970: 1_800_000_000), day: TimeInterval = 86_400
        let long = invoice(created: 1_800_000_000, expiry: 60 * 86_400)
        let other = invoice(hash: "p")
        var book = InvoicePayBook()
        book.begin(long, now: start)
        book.end(InvoicePayBook.key(long), .unclear, now: start)
        book.begin(other, now: start + 59 * day)
        XCTAssertEqual(book.state(InvoicePayBook.key(long)), .unclear)
        book.begin(invoice(hash: "z"), now: start + 61 * day)
        XCTAssertNil(book.state(InvoicePayBook.key(long)))
        XCTAssertEqual(book.state(InvoicePayBook.key(other)), .paying, "one still being paid is never dropped")
    }

    func testAStateFromANewerVersionReadsAsUnclear() throws {
        let text = #"{"entries":{"ab":{"state":"later","at":0,"keepUntil":9e9}}}"#
        XCTAssertEqual(try JSONDecoder().decode(InvoicePayBook.self, from: Data(text.utf8)).state("ab"), .unclear)
    }

    /// The two places that hand a person's invoice to a wallet both go through the record.
    func testPayPathsUseTheRecord() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HavenApp")
        for path in ["Services/Cashu/ZapPayer.swift", "Views/Wallet/WalletMoveSatsOutView.swift"] {
            let text = try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
            XCTAssertTrue(text.contains("InvoicePayments.shared.run("), path)
        }
    }
}
