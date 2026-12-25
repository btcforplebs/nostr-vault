import XCTest
@testable import MediaLogic

/// Numbers a server, a wallet or a typo can make too large. Each of these
/// used to stop the app.
final class WalletNumbersTests: XCTestCase {
    // MARK: A Lightning server's range

    func testAMinimumNearTheLargestNumberIsReadNotTrapped() {
        for top in [Int.max, Int.max - 1, Int.max - 806] {
            let range = LNURLAmountRange(minMsat: top, maxMsat: top)
            XCTAssertEqual(range.minSats, Int.max / 1000 + 1)
            XCTAssertEqual(range.check(sats: 1_000), .tooSmall(minSats: Int.max / 1000 + 1))
        }
    }

    func testMinimumStillRoundsUpToWholeSats() {
        let cases = [(0, 0), (1, 1), (999, 1), (1_000, 1), (1_001, 2), (1_999, 2), (2_000, 2), (-1, 0), (-5_000, -5)]
        for (msat, sats) in cases {
            XCTAssertEqual(LNURLAmountRange.satsRoundedUp(msat: msat), sats, "\(msat)")
        }
    }

    // MARK: Create Invoice

    func testCreateInvoiceTakesAnyRealAmount() {
        XCTAssertEqual(WalletRules.invoiceMsats(fromText: "1"), 1_000)
        XCTAssertEqual(WalletRules.invoiceMsats(fromText: "5000000"), 5_000_000_000)
        XCTAssertEqual(WalletRules.invoiceMsats(fromText: "2100000000000000"), 2_100_000_000_000_000_000)
    }

    func testCreateInvoiceRefusesWhatNoWalletCanHold() {
        for text in ["", "0", "-5", "abc", "2100000000000001", "99999999999999999", "9223372036854775807",
                     "99999999999999999999999"] {
            XCTAssertNil(WalletRules.invoiceMsats(fromText: text), text)
        }
    }

    // MARK: A wallet's balance

    func testABalanceNoNumberHoldsIsNotOne() {
        XCTAssertNil(WalletTransaction.number(1e300))
        XCTAssertNil(WalletTransaction.number(Double.infinity))
        XCTAssertNil(WalletTransaction.number(Double.nan))
        XCTAssertNil(WalletTransaction.number("lots"))
        XCTAssertNil(WalletTransaction.number(nil))
    }

    func testABalanceIsReadHoweverTheWalletWritesIt() {
        XCTAssertEqual(WalletTransaction.number(21_000), 21_000)
        XCTAssertEqual(WalletTransaction.number("21000"), 21_000)
        XCTAssertEqual(WalletTransaction.number(21_000.9), 21_000)
    }

    /// The screens can't be built here, so this reads their source.
    func testTheScreensUseTheseRules() throws {
        let invoice = try AppSource.read("Views/Wallet/WalletLightningTab+Actions.swift")
        XCTAssertTrue(invoice.contains("WalletRules.invoiceMsats(fromText: receiveAmountSats)"))
        XCTAssertFalse(invoice.contains("sats * 1000"))
        let balance = try AppSource.read("Services/NWC/NWCService+Balance.swift")
        XCTAssertTrue(balance.contains("WalletTransaction.number(balanceVal)"))
        XCTAssertFalse(balance.contains("Int(balanceDbl)"))
        for path in ["Services/Audio/BoostSender.swift", "Services/Audio/ValueStreamPayer.swift"] {
            let code = try AppSource.read(path)
            XCTAssertTrue(code.contains("LNURLAmountRange.satsRoundedUp(msat: pay.minSendable)"), path)
            XCTAssertFalse(code.contains("minSendable + 999"), path)
        }
    }
}

/// The app's own source files, for screens this package can't build.
enum AppSource {
    static func read(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("HavenApp")
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    /// The text from `start` up to the next `end` after it.
    static func part(_ path: String, from start: String, to end: String,
                     file: StaticString = #filePath, line: UInt = #line) throws -> String {
        let code = try read(path)
        let from = try XCTUnwrap(code.range(of: start), "\(path) has no \(start)", file: file, line: line)
        let rest = code[from.lowerBound...]
        let stop = rest.range(of: end, range: from.upperBound..<rest.endIndex)?.lowerBound ?? rest.endIndex
        return String(rest[..<stop])
    }
}
