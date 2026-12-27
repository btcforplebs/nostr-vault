import XCTest
@testable import MediaLogic

/// A zap or boost is paid by the wallet it started with, or not at all.
final class PayingWalletTests: XCTestCase {
    private let a = "nostr+walletconnect://a?relay=wss://r&secret=1", b = "nostr+walletconnect://b?relay=wss://r&secret=2"

    /// The wallet after the saved link went through `links`, starting at the first.
    private func wallet(_ links: [String], pays: ZapWallet = .nwc, app: WalletApp = .other) -> PayingWallet {
        var turn = NWCLinkTurn()
        for (old, new) in zip(links, links.dropFirst()) { _ = turn.saved(old: old, new: new) }
        return PayingWallet(wallet: pays, turn: turn, linked: !links.last!.isEmpty, app: app)
    }

    func testTheWalletFromTheTapPaysOrNothingDoes() {
        let start = wallet([a])
        XCTAssertTrue(start.holds(now: wallet([a])))
        XCTAssertTrue(start.holds(now: wallet([a, a])), "the same link saved again")
        XCTAssertFalse(start.holds(now: wallet([a, ""])), "disconnected")
        XCTAssertFalse(start.holds(now: wallet([a, b])), "replaced")
        XCTAssertFalse(start.holds(now: wallet([a, "", a])), "connected again")
        XCTAssertFalse(start.holds(now: wallet([a], pays: .cashu)), "the built-in wallet picked")
        XCTAssertFalse(start.holds(now: wallet([a, ""], pays: .cashu)), "disconnected, so the built-in one pays")
        XCTAssertFalse(wallet([""]).holds(now: wallet(["", a])), "the first link, connected after the tap")
    }

    func testTheBuiltInWalletDoesNotMindTheLink() {
        let start = wallet([a], pays: .cashu, app: .zeus)
        XCTAssertTrue(start.holds(now: wallet([a, ""], pays: .cashu)))
        XCTAssertFalse(start.holds(now: wallet([a])))
        XCTAssertEqual(start.app, .other, "Zeus isn't what pays")
    }

    /// "Zeus never got this zap … zap again" only for a zap Zeus was asked to pay.
    func testZapAgainIsOnlySaidByTheWalletThatWasAsked() {
        func end(_ start: PayingWallet, _ now: PayingWallet) -> WalletAppRules.UnansweredZapEnd {
            WalletAppRules.unansweredZapEnd(walletReplied: false, app: start.appIfUnanswered(now: now))
        }
        let zeus = wallet([a], app: .zeus)
        XCTAssertEqual(end(zeus, zeus), .neverReceived(.zeus))
        XCTAssertEqual(end(wallet([a]), wallet([a, b], app: .zeus)), .unconfirmed, "switched to Zeus while waiting")
        XCTAssertEqual(end(zeus, wallet([a, ""])), .unconfirmed, "Zeus was disconnected: it may still pay")
    }

    // MARK: - Wiring (these can't be built here)

    func testTheWalletIsReadAtTheTapAndGoesAllTheWay() throws {
        try assertOrder("Services/ZapService.swift",
                        ["let wallet = wallet ?? ZapPayer.activeWallet(", "await pending.claim(", "started: wallet,"])
        let service = try AppSource.read("Services/ZapService.swift")
        XCTAssertFalse(service.contains("WalletAppTag.app("), "the app is the one from the tap")
        let failed = try AppSource.part(of: "Services/ZapService.swift", from: "case .failed(let error) where ZapPayer.walletWentAway(error):", to: "case .failed(let error):")
        XCTAssertTrue(failed.contains("throw ZapError.walletChanged"))
        try assertOrder("Views/Audio/BoostSheet.swift", ["wallet: ZapPayer.activeWallet(", "Task {", "BoostSender.send("])
        try assertOrder("Views/Audio/SongSplitZapSheet.swift",
                        ["let wallet = ZapPayer.activeWallet(", "Task {", "wallet: wallet)", "catch ZapService.ZapError.walletChanged",
                         "in parts[index...]", "return"])
        try assertOrder("Services/Cashu/ZapPayer.swift",
                        ["InvoicePayments.shared.run(", "started?.wallet", "!started.holds(now: activeWallet(accountHex: account, using: pinned))",
                         "throw PayingWallet.Changed()", "NWCService.payInvoice(", "started: started", "CashuWalletService.wallet("])
        try assertOrder("Services/Audio/BoostSender.swift", ["context.wallet.holds(now:", "started: context.wallet", "ZapPayer.walletWentAway(error)", ".walletChanged"])
    }

    /// The share card and the Wallet tab ask for the invoice after the tap too.
    func testPayingAnAddressKeepsTheWalletFromTheTap() throws {
        try assertOrder("Views/SharePortal/PayReviewView.swift", ["let wallet = ZapPayer.activeWallet(", "Task {", "PayShareHandler.payLNURL(", "wallet: wallet)"])
        try assertOrder("Services/SharePortal/Handlers/PayShareHandler.swift",
                        ["static func payLNURL(", "ZapPayer.activeWallet(accountHex: payer)", "fetchInvoice(", "started.holds(now:", "throw PayingWallet.Changed()",
                         "PayShareAttempts.mark(intent.id, .tried)", "started: started)", "ZapPayer.walletWentAway(error)", "PayShareAttempts.clear(intent.id)"])
        try assertOrder("Views/Wallet/WalletLightningTab+LNURL.swift",
                        ["let wallet = ZapPayer.activeWallet(", "using: .nwc)", "Task {", "fetchInvoice(", "using: .nwc, started: wallet)"])
    }

    /// Two Pays on one share, the card closed and opened again while the first waits: the second stops.
    func testAShareIsCheckedAgainRightBeforeItIsMarkedTried() throws {
        let pay = try AppSource.part(of: "Services/SharePortal/Handlers/PayShareHandler.swift", from: "static func payLNURL(", to: "PayShareAttempts.mark(intent.id, .tried)")
        let check = try XCTUnwrap(pay.range(of: "guard PayShareAttempts.state(intent.id) == nil else { throw PayError.alreadyTried }", options: .backwards))
        XCTAssertGreaterThan(check.lowerBound, try XCTUnwrap(pay.range(of: "await ", options: .backwards)).upperBound, "nothing waits between the check and the mark")
    }

    private func assertOrder(_ path: String, _ marks: [String]) throws {
        let text = try AppSource.read(path)
        var from = text.startIndex
        for mark in marks {
            let found = try XCTUnwrap(text.range(of: mark, range: from..<text.endIndex), "\(path): \(mark)")
            from = found.upperBound
        }
    }
}
