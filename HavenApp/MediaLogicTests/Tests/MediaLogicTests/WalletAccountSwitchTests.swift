import XCTest
@testable import MediaLogic

/// What the Wallet page says is about the wallet and account on screen, not
/// the ones before a switch.
final class WalletAccountSwitchTests: XCTestCase {
    // MARK: The balance read

    func testAnAnswerForTheWalletBeforeDoesNotCount() throws {
        var reads = WalletReadTurn()
        let old = try XCTUnwrap(reads.start())
        reads.walletChanged()
        XCTAssertFalse(reads.loading, "the new wallet isn't loading yet")
        let new = try XCTUnwrap(reads.start(), "the new wallet can be read while the old one is still answering")
        XCTAssertFalse(reads.finish(old))
        XCTAssertTrue(reads.loading, "the old answer doesn't end the new wallet's read")
        XCTAssertTrue(reads.finish(new))
        XCTAssertFalse(reads.loading)
    }

    func testOneReadAtATimePerWallet() throws {
        var reads = WalletReadTurn()
        let read = try XCTUnwrap(reads.start())
        XCTAssertNil(reads.start())
        XCTAssertTrue(reads.finish(read))
        XCTAssertNotNil(reads.start())
    }

    func testTheBalanceStoreChecksBeforeItShowsAnything() throws {
        let store = "Services/NWC/NWCBalanceStore.swift"
        let refresh = try AppSource.part(store, from: "func refresh() async", to: "private func record")
        let check = try XCTUnwrap(refresh.range(of: "guard reads.finish(read)"))
        let after = refresh[check.upperBound...]
        XCTAssertTrue(after.contains("error = problem"))
        XCTAssertFalse(refresh[..<check.lowerBound].contains("self.error ="))
        XCTAssertTrue(try AppSource.part(store, from: "func show(uri", to: "func set(").contains("reads.walletChanged()"))
    }

    // MARK: The built-in wallet

    func testMoveYourSatsOutPaysFromTheWalletItShowed() throws {
        let move = try AppSource.read("Views/Wallet/WalletMoveSatsOutView.swift")
        XCTAssertTrue(move.contains("CashuWalletService.wallet(accountHex: accountHex)"))
        XCTAssertFalse(move.contains("ZapPayer.activeAccountHex()"))
    }

    func testTheBuiltInWalletCardIsAboutTheOpenAccount() throws {
        let card = try AppSource.read("Views/Wallet/WalletCashuSlot.swift")
        XCTAssertTrue(card.contains("loadedFor == account && shows"))
        XCTAssertTrue(card.contains(".task(id: account)"))
        XCTAssertTrue(card.contains("account == ZapPayer.activeAccountHex() else { return }"))
        XCTAssertTrue(card.contains("WalletMoveSatsOutView(accountHex: account,"))
    }

    // MARK: The Lightning address

    func testARefusedAddressStaysTyped() throws {
        let refused = try AppSource.part("Views/Wallet/WalletLightningAddressCard.swift",
                                         from: "onRefused: {", to: "})")
        XCTAssertTrue(refused.contains("shown = shownBefore?.lud16 ?? \"\""),
                      "the box differs from the profile again, so the old address doesn't replace it")
        XCTAssertTrue(refused.contains("guard account == pubkey"))
    }

    func testTheOfferSpeaksForTheAccountThatTookIt() throws {
        let offer = try AppSource.read("Views/Wallet/WalletLightningAddressOffer.swift")
        XCTAssertTrue(offer.contains("if let saved, outcomeFor == account"))
        XCTAssertTrue(offer.contains("if let error, outcomeFor == account"))
    }
}
