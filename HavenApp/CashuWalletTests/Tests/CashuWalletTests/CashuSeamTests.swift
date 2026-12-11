import XCTest
@testable import CashuWallet

/// The engine-free parts: reply decoding, the mint order, the per-account choice.
final class CashuSeamTests: XCTestCase {
    func testReplyResult() throws {
        let data = try CashuBridge.reply(Data(#"{"ok":true,"result":{"total":5,"reserved":0,"in_flight":0,"warn":false}}"#.utf8))
        let b = try JSONDecoder().decode(CashuBalance.self, from: data)
        XCTAssertEqual(b.total, 5)
        XCTAssertNil(b.perMint)
        XCTAssertEqual(try CashuBridge.reply(Data(#"{"ok":true}"#.utf8)), Data("null".utf8))
        XCTAssertEqual(try JSONDecoder().decode(UInt64.self, from: CashuBridge.reply(Data(#"{"ok":true,"result":42}"#.utf8))), 42)
    }

    func testReplyErrorCarriesCode() {
        XCTAssertThrowsError(try CashuBridge.reply(Data(#"{"ok":false,"error":"wallet: x","code":"pending"}"#.utf8))) {
            let e = $0 as? CashuError
            XCTAssertEqual(e?.code, "pending")
            XCTAssertEqual(e?.message, "wallet: x")
            XCTAssertEqual(e?.mayStillSettle, true)
        }
        XCTAssertThrowsError(try CashuBridge.reply(Data("not json".utf8))) {
            XCTAssertEqual(($0 as? CashuError)?.code, "error")
        }
    }

    func testPayOrderBiggestFirstSkipsEmpty() {
        let b = CashuBalance(total: 30, perMint: ["https://b": 10, "https://a": 10, "https://c": 20, "https://z": 0],
                             reserved: 0, inFlight: 0, warn: false)
        XCTAssertEqual(CashuWalletService.payOrder(b).map(\.mint), ["https://c", "https://a", "https://b"])
    }

    func testOnlyPreSpendRefusalsTryAnotherMint() {
        for code in ["not_enough", "no_change", "unknown_mint"] {
            XCTAssertTrue(CashuWalletService.triesNextMint(code), code)
        }
        for code in ["pending", "busy", "error", "already_spent", "not_paid"] {
            XCTAssertFalse(CashuWalletService.triesNextMint(code), code)
        }
    }

    func testPayZapsWithDefaultsToNWCPerAccount() throws {
        let suite = "cashu-seam-\(UUID().uuidString)"
        let d = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { d.removePersistentDomain(forName: suite) }
        let a = String(repeating: "a", count: 64), b = String(repeating: "b", count: 64)
        XCTAssertEqual(PayZapsWith.choice(accountHex: a, defaults: d), .nwc)
        XCTAssertNil(PayZapsWith.stored(accountHex: a, defaults: d))
        PayZapsWith.set(.cashu, accountHex: a.uppercased(), defaults: d)
        XCTAssertEqual(PayZapsWith.choice(accountHex: a, defaults: d), .cashu)
        XCTAssertEqual(PayZapsWith.choice(accountHex: b, defaults: d), .nwc)
        d.set("lightning-bank", forKey: PayZapsWith.key(accountHex: b))
        XCTAssertEqual(PayZapsWith.choice(accountHex: b, defaults: d), .nwc)
        PayZapsWith.clear(accountHex: a, defaults: d)
        XCTAssertEqual(PayZapsWith.choice(accountHex: a, defaults: d), .nwc)
        PayZapsWith.set(.cashu, accountHex: "", defaults: d)
        XCTAssertEqual(PayZapsWith.choice(accountHex: "", defaults: d), .nwc)
    }
}

/// Where the wallet is kept (A2, design §4 risk 4): one place warns.
final class CashuVaultCopiesTests: XCTestCase {
    func testOnePlaceWarnsTwoDoNot() {
        let one = CashuVaultCopies(thisVault: true, desktopVaults: 0)
        XCTAssertTrue(one.warnOneCopy)
        XCTAssertEqual(one.places, 1)
        XCTAssertTrue(one.line.contains("only on this device"))
        let two = CashuVaultCopies(thisVault: true, desktopVaults: 1)
        XCTAssertFalse(two.warnOneCopy)
        XCTAssertEqual(two.places, 2)
        XCTAssertTrue(two.line.contains("1 desktop Vault"))
    }

    func testUnconfirmedCountsNothing() {
        for unsure in [CashuVaultCopies(thisVault: nil, desktopVaults: 2), CashuVaultCopies(thisVault: false, desktopVaults: 2)] {
            XCTAssertEqual(unsure.places, 0)
            XCTAssertFalse(unsure.warnOneCopy)
            XCTAssertFalse(unsure.line.contains("kept on"))
        }
    }
}

/// A new wallet only after every place the wallet could be has answered
/// (Tron #2667 must-fix, then G1/G2 in RESEARCH/NV_CASHU_A3_NEW_WALLET_GATE_HOLES.md):
/// the user asked, every paired desktop Vault caught up well from a run
/// started after the ask, the Vault read after them was empty, and on a Mac
/// with other devices the user cleared them.
final class CashuNewWalletGateTests: XCTestCase {
    typealias C = CashuNewWalletGate.CatchUp

    func testNoDesktopEmptyReadAfterAskAllows() {
        XCTAssertTrue(CashuNewWalletGate.allows(.noWallet, readAt: 100, askedAt: 100, desktops: [], caughtUp: [:]))
    }

    func testReadBeforeTheAskBlocks() {
        XCTAssertFalse(CashuNewWalletGate.allows(.noWallet, readAt: 99, askedAt: 100, desktops: [], caughtUp: [:]))
        XCTAssertFalse(CashuNewWalletGate.allows(.noWallet, readAt: 100, askedAt: nil, desktops: [], caughtUp: [:]))
    }

    func testDesktopNeverCaughtUpBlocks() {
        XCTAssertFalse(CashuNewWalletGate.allows(.noWallet, readAt: 200, askedAt: 100, desktops: ["a"], caughtUp: [:]))
        XCTAssertEqual(CashuNewWalletGate.waitingFor(readAt: 200, askedAt: 100, desktops: ["a"], caughtUp: [:]), ["a"])
    }

    /// G1: a good catch-up from BEFORE the ask (a week-old one, while the Mac
    /// made a wallet yesterday) no longer counts.
    func testG1CatchUpStartedBeforeTheAskBlocks() {
        let old = ["a": C(from: 10, at: 20)]
        XCTAssertFalse(CashuNewWalletGate.allows(.noWallet, readAt: 200, askedAt: 100, desktops: ["a"], caughtUp: old))
        // A run already going at the ask ends after it but started before: still blocked.
        let straddle = ["a": C(from: 99, at: 150)]
        XCTAssertFalse(CashuNewWalletGate.allows(.noWallet, readAt: 200, askedAt: 100, desktops: ["a"], caughtUp: straddle))
    }

    /// G1: only a done line stamps `caughtUp`; a failed or adopted copy
    /// (Record.finished / adopt) leaves it empty, so it can't open the gate.
    func testG1FreshGoodCatchUpThenReadAllows() {
        let fresh = ["a": C(from: 100, at: 150)]
        XCTAssertTrue(CashuNewWalletGate.allows(.noWallet, readAt: 160, askedAt: 100, desktops: ["a"], caughtUp: fresh))
        // The read must come after the catch-up ended.
        XCTAssertFalse(CashuNewWalletGate.allows(.noWallet, readAt: 140, askedAt: 100, desktops: ["a"], caughtUp: fresh))
        XCTAssertEqual(CashuNewWalletGate.waitingFor(readAt: nil, askedAt: 100, desktops: ["a"], caughtUp: fresh), [])
    }

    func testEveryDesktopMustCatchUp() {
        let one = ["a": C(from: 100, at: 110)]
        XCTAssertFalse(CashuNewWalletGate.allows(.noWallet, readAt: 200, askedAt: 100, desktops: ["a", "b"], caughtUp: one))
        XCTAssertEqual(CashuNewWalletGate.waitingFor(readAt: 200, askedAt: 100, desktops: ["a", "b"], caughtUp: one), ["b"])
        let both = ["a": C(from: 100, at: 110), "b": C(from: 120, at: 130)]
        XCTAssertTrue(CashuNewWalletGate.allows(.noWallet, readAt: 200, askedAt: 100, desktops: ["a", "b"], caughtUp: both))
    }

    /// G2: on a Mac with other devices paired, the read alone never allows.
    func testG2MacWithOtherDevicesNeedsThemCleared() {
        XCTAssertFalse(CashuNewWalletGate.allows(.noWallet, readAt: 100, askedAt: 100, desktops: [], caughtUp: [:],
                                                 phones: ["p"], phonesCleared: false))
        XCTAssertTrue(CashuNewWalletGate.allows(.noWallet, readAt: 100, askedAt: 100, desktops: [], caughtUp: [:],
                                                phones: ["p"], phonesCleared: true))
        // Cleared, but the read found something: still no.
        XCTAssertFalse(CashuNewWalletGate.allows(.cantReachVault, readAt: 100, askedAt: 100, desktops: [], caughtUp: [:],
                                                 phones: ["p"], phonesCleared: true))
    }

    func testOnlyAnEmptyReadAllows() {
        for outcome: CashuRestoreOutcome? in [nil, .cantReachVault, .cantOpen("x"), .keyConflict, .failed("x"),
                                              .restored(CashuRestoreReport(walletFound: true, added: 1, deleted: 0, quotes: 0))] {
            XCTAssertFalse(CashuNewWalletGate.allows(outcome, readAt: 100, askedAt: 100, desktops: [], caughtUp: [:]), "\(String(describing: outcome))")
        }
        XCTAssertFalse(CashuNewWalletGate.allows(.noWallet, readAt: nil, askedAt: 100, desktops: [], caughtUp: [:]))
    }

    func testReadAgainUnlessFullyRestored() {
        XCTAssertTrue(CashuRestoreOutcome.noWallet.readAgain)
        XCTAssertFalse(CashuRestoreOutcome.restored(CashuRestoreReport(walletFound: true, added: 1, deleted: 0, quotes: 0)).readAgain)
        var part = CashuRestoreReport(walletFound: true, added: 1, deleted: 0, quotes: 0)
        part.unopened = 2
        XCTAssertTrue(CashuRestoreOutcome.restored(part).readAgain)
    }

    // MARK: Drain-only card (PR #3560, Tron M1 / L1)

    func testSettledBalanceRecoversFirstOnlyWhenSomethingIsPending() async throws {
        let empty = CashuBalance(total: 7, perMint: nil, reserved: 0, inFlight: 0, warn: false)
        var calls: [String] = []
        _ = try await CashuWalletService.settledBalance(
            pending: { calls.append("pending"); return 1 },
            recover: { calls.append("recover") },
            balance: { calls.append("balance"); return empty })
        XCTAssertEqual(calls, ["pending", "recover", "balance"], "an unsettled move-out is finished before the card reads")

        calls = []
        _ = try await CashuWalletService.settledBalance(
            pending: { calls.append("pending"); return 0 },
            recover: { calls.append("recover") },
            balance: { calls.append("balance"); return empty })
        XCTAssertEqual(calls, ["pending", "balance"], "nothing pending: no mint call")
    }

    func testSettledBalanceStillReadsWhenRecoverOrPendingFails() async throws {
        let b = CashuBalance(total: 0, perMint: nil, reserved: 0, inFlight: 40, warn: false)
        let got = try await CashuWalletService.settledBalance(
            pending: { 1 }, recover: { throw CashuError(code: "error", message: "mint offline") }, balance: { b })
        XCTAssertEqual(got, b, "the card shows what is there even when the mint can't be reached")
        let got2 = try await CashuWalletService.settledBalance(
            pending: { throw CashuError(code: "error", message: "x") }, recover: { XCTFail("no recover") }, balance: { b })
        XCTAssertEqual(got2, b)
    }

    func testLargestSendIsOneMint() {
        let b = CashuBalance(total: 3_000, perMint: ["https://a": 1_000, "https://b": 2_000], reserved: 0, inFlight: 0, warn: false)
        XCTAssertEqual(CashuWalletService.largestSend(b), 2_000, "a move-out melts at one mint")
        XCTAssertEqual(CashuWalletService.largestSend(CashuBalance(total: 0, perMint: nil, reserved: 0, inFlight: 0, warn: false)), 0)
    }
}
