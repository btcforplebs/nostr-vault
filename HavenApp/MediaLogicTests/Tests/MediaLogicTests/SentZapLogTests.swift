import XCTest
@testable import MediaLogic

/// The on-device log of zaps sent, behind the Dashboard's "sats you zapped".
final class SentZapLogTests: XCTestCase {
    private let me = String(repeating: "a", count: 64)
    private let other = String(repeating: "b", count: 64)
    private var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("sentzaplog-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    func testEntriesOlderThan48HoursAreDropped() {
        let now = 1_800_000_000
        let old = SentZap(at: now - 49 * 3600, sats: 1, paymentHash: "old")
        let recent = SentZap(at: now - 47 * 3600, sats: 2, paymentHash: "recent")
        let kept = SentZapLog.adding(SentZap(at: now, sats: 3, paymentHash: "new"), to: [old, recent], now: now)
        XCTAssertEqual(kept.map(\.paymentHash), ["recent", "new"])
    }

    func testOnePaymentIsWrittenOnce() {
        let now = 1_800_000_000
        let first = SentZap(at: now - 10, sats: 21, paymentHash: "h")
        let kept = SentZapLog.adding(SentZap(at: now, sats: 21, paymentHash: "h"), to: [first], now: now)
        XCTAssertEqual(kept, [first])
    }

    func testEachAccountHasItsOwnLog() {
        SentZapLog.record(account: me, sats: 21, invoice: "lnbc210n1pvjluez", in: dir)
        SentZapLog.record(account: me, sats: 50, invoice: "lnbc500n1pvjluez", in: dir)
        XCTAssertEqual(SentZapLog.load(account: me, in: dir).map(\.sats), [21, 50])
        XCTAssertEqual(SentZapLog.load(account: other, in: dir), [])
        // Only time, sats and the payment's key are kept.
        let saved = try! JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent(SentZapLog.fileName(account: me)))) as! [[String: Any]]
        XCTAssertEqual(Set(saved[0].keys), ["at", "sats", "paymentHash"])
    }

    func testNothingIsWrittenWithoutAnAccountOrAnAmount() {
        SentZapLog.record(account: "", sats: 21, invoice: "lnbc210n1pvjluez", in: dir)
        SentZapLog.record(account: me, sats: 0, invoice: "lnbc210n1pvjluez", in: dir)
        XCTAssertEqual(SentZapLog.load(account: me, in: dir), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent(SentZapLog.fileName(account: "")).path))
    }

    /// Delete Account removes every file named after the account's key.
    func testRemovingTheAccountErasesItsLog() {
        XCTAssertTrue(AccountDataSweep.belongs(SentZapLog.fileName(account: me), hex: me, npub: ""))
        XCTAssertFalse(AccountDataSweep.belongs(SentZapLog.fileName(account: me), hex: other, npub: ""))
    }
}
