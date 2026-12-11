import XCTest
@testable import MediaLogic

/// The Wallet screen's rules (plan RESEARCH/NV_WALLET_ZAP_SETUP_PLAN_2026_12_10.md
/// §2b-§2d, §4 answers): who pays, when bolts show, the once-only auto-on.
final class WalletRulesTests: XCTestCase {
    // MARK: canZap

    func testCanZapNeedsAWalletTheSwitchAndASigner() {
        XCTAssertTrue(WalletRules.canZap(hasNWC: true, hasCashu: false, zapButtonsOn: true, canSign: true))
        XCTAssertTrue(WalletRules.canZap(hasNWC: false, hasCashu: true, zapButtonsOn: true, canSign: true),
                      "a Cashu-only account zaps too")
        XCTAssertFalse(WalletRules.canZap(hasNWC: false, hasCashu: false, zapButtonsOn: true, canSign: true),
                       "no wallet: no bolt anywhere (§4 Q3)")
        XCTAssertFalse(WalletRules.canZap(hasNWC: true, hasCashu: true, zapButtonsOn: false, canSign: true))
        XCTAssertFalse(WalletRules.canZap(hasNWC: true, hasCashu: false, zapButtonsOn: true, canSign: false),
                       "a read-only sign-in can't sign the zap request")
    }

    // MARK: payer

    func testPayerIsTheOnlyWalletOrTheSavedChoice() {
        XCTAssertNil(WalletRules.payer(hasNWC: false, hasCashu: false, stored: .cashu))
        XCTAssertEqual(WalletRules.payer(hasNWC: true, hasCashu: false, stored: .cashu), .nwc,
                       "a saved choice naming a wallet that isn't there never wins")
        XCTAssertEqual(WalletRules.payer(hasNWC: false, hasCashu: true, stored: .nwc), .cashu)
        XCTAssertEqual(WalletRules.payer(hasNWC: true, hasCashu: true, stored: .cashu), .cashu)
        XCTAssertEqual(WalletRules.payer(hasNWC: true, hasCashu: true, stored: nil), .nwc)
    }

    func testChoiceToSaveFixesAChoiceNamingAMissingWallet() {
        // A silent Cashu restore with NWC never linked: ZapPayer defaults to
        // NWC and would fail every zap until the choice says Cashu.
        XCTAssertEqual(WalletRules.choiceToSave(hasNWC: false, hasCashu: true, stored: nil), .cashu)
        XCTAssertEqual(WalletRules.choiceToSave(hasNWC: false, hasCashu: true, stored: .nwc), .cashu)
        XCTAssertNil(WalletRules.choiceToSave(hasNWC: false, hasCashu: true, stored: .cashu))
        XCTAssertEqual(WalletRules.choiceToSave(hasNWC: true, hasCashu: false, stored: .cashu), .nwc)
        XCTAssertNil(WalletRules.choiceToSave(hasNWC: true, hasCashu: true, stored: nil), "both: the user's pick stands")
        XCTAssertNil(WalletRules.choiceToSave(hasNWC: false, hasCashu: false, stored: .nwc))
    }

    /// The last-added rule (§4 Q7): adding a wallet writes it as the payer.
    func testLastAddedWalletPaysThroughPayZapsWith() {
        let d = UserDefaults(suiteName: "WalletRulesTests.\(UUID().uuidString)")!
        let a = String(repeating: "ab", count: 32)
        PayZapsWith.set(.nwc, accountHex: a, defaults: d)      // NWC linked first
        PayZapsWith.set(.cashu, accountHex: a, defaults: d)    // then the built-in wallet
        let stored = PayZapsWith.stored(accountHex: a, defaults: d)
        XCTAssertEqual(WalletRules.payer(hasNWC: true, hasCashu: true, stored: stored), .cashu)
    }

    // MARK: zap switch

    func testSwitchCarriesOverATypedLightningEmoji() {
        XCTAssertTrue(WalletRules.zapButtonsOn(storedText: "⚡️"))
        XCTAssertTrue(WalletRules.zapButtonsOn(storedText: "⚡"), "bare U+26A1")
        XCTAssertTrue(WalletRules.zapButtonsOn(storedText: "🔥⚡️"))
        XCTAssertFalse(WalletRules.zapButtonsOn(storedText: ""))
        XCTAssertFalse(WalletRules.zapButtonsOn(storedText: "🔥"))
        XCTAssertTrue(WalletRules.zapButtonsOn(storedText: WalletRules.storedText(zapButtonsOn: true)))
        XCTAssertFalse(WalletRules.zapButtonsOn(storedText: WalletRules.storedText(zapButtonsOn: false)))
    }

    func testFirstWalletTurnsZapButtonsOnOnlyOnce() {
        XCTAssertTrue(WalletRules.turnsZapButtonsOn(hadWallet: false, autoOnDone: false, enabled: true))
        XCTAssertFalse(WalletRules.turnsZapButtonsOn(hadWallet: true, autoOnDone: false, enabled: true),
                       "a second wallet doesn't touch the switch")
        XCTAssertFalse(WalletRules.turnsZapButtonsOn(hadWallet: false, autoOnDone: true, enabled: true),
                       "turned off after the first auto-on: reconnecting keeps it off")
        XCTAssertFalse(WalletRules.turnsZapButtonsOn(hadWallet: false, autoOnDone: false, enabled: false))
        XCTAssertTrue(WalletRules.zapButtonsOnWithFirstWallet, "§4 Q1 suggested answer: on, Apple included")
    }

    /// Tron #3487 should-fix: an upgrader with a link and zap buttons off
    /// must not get them switched on by a disconnect + reconnect.
    func testAnUpgraderWithAWalletNeverGetsTheAutoOn() {
        XCTAssertTrue(WalletRules.marksAutoOnDone(hasWallet: true, autoOnDone: false))
        XCTAssertFalse(WalletRules.marksAutoOnDone(hasWallet: false, autoOnDone: false), "a new user keeps the auto-on")
        XCTAssertFalse(WalletRules.marksAutoOnDone(hasWallet: true, autoOnDone: true))
        // After the mark, Disconnect then Connect: no auto-on.
        XCTAssertFalse(WalletRules.turnsZapButtonsOn(hadWallet: false, autoOnDone: true, enabled: true))
    }

    // MARK: amounts

    /// Tron #3487 must-fix: 17 digits overflowed `sats * 1000` and crashed.
    func testOtherAmountIsCappedAndNeverOverflows() {
        XCTAssertEqual(WalletRules.zapSats(fromText: "250"), 250)
        XCTAssertEqual(WalletRules.zapSats(fromText: " 2,100 "), 2_100)
        XCTAssertEqual(WalletRules.zapSats(fromText: "1000000"), WalletRules.maxZapSats)
        XCTAssertNil(WalletRules.zapSats(fromText: "1000001"))
        XCTAssertNil(WalletRules.zapSats(fromText: "99999999999999999"))
        XCTAssertNil(WalletRules.zapSats(fromText: String(repeating: "9", count: 40)))
        XCTAssertNil(WalletRules.zapSats(fromText: "0"))
        XCTAssertNil(WalletRules.zapSats(fromText: ""))
        XCTAssertNil(WalletRules.zapSats(fromText: "abc"))
        XCTAssertNil(WalletRules.zapSats(fromText: "١٢٣"), "non-ASCII digits are not read")
    }

    func testNewUsersGet21SatsAndSavedValuesStay() throws {
        XCTAssertEqual(HavenConfig().defaultZapAmount, 21_000)
        let saved = try JSONDecoder().decode(HavenConfig.self, from: Data(#"{"defaultZapAmount": 1000}"#.utf8))
        XCTAssertEqual(saved.defaultZapAmount, 1_000, "an existing user's 1 sat is kept")
        XCTAssertEqual(WalletRules.zapPresets, [21, 100, 500, 1_000])
    }

    // MARK: link checks

    func testRelayHostAndLooksLikeNWC() {
        let uri = "nostr+walletconnect://" + String(repeating: "a", count: 64)
            + "?relay=wss%3A%2F%2Frelay.getalby.com%2Fv1&secret=" + String(repeating: "b", count: 64)
        XCTAssertEqual(WalletRules.nwcRelayHost(uri), "relay.getalby.com")
        XCTAssertTrue(WalletRules.looksLikeNWC(uri))
        XCTAssertTrue(WalletRules.looksLikeNWC("  " + uri + "\n"))
        XCTAssertFalse(WalletRules.looksLikeNWC("lnbc10n1p..."))
        XCTAssertFalse(WalletRules.looksLikeNWC("nostr+walletconnect://abc?secret=x"), "no relay")
        XCTAssertFalse(WalletRules.looksLikeNWC("nostr+walletconnect://abc?relay=wss://r.example"), "no secret")
        XCTAssertNil(WalletRules.nwcRelayHost("nostr+walletconnect://abc"))
    }

    // MARK: - NWC only: the built-in wallet stays while it holds money

    func testMinibitsLink() {
        XCTAssertEqual(WalletRules.minibitsAppStoreURL.host, "apps.apple.com")
        XCTAssertTrue(WalletRules.minibitsAppStoreURL.path.hasSuffix("id6744454479"))
    }

    func testBuiltInWalletShowsUntilProvablyEmpty() {
        func shows(_ t: UInt64?, _ r: UInt64?, _ f: UInt64?) -> Bool {
            WalletRules.showsBuiltInWallet(total: t, reserved: r, inFlight: f)
        }
        XCTAssertTrue(shows(1, 0, 0), "sats left")
        XCTAssertTrue(shows(0, 5, 0), "sats held for a payment")
        XCTAssertTrue(shows(0, 0, 7), "a payment in flight")
        XCTAssertTrue(shows(nil, nil, nil), "balance not read yet or unreadable: never hide money")
        XCTAssertTrue(shows(0, nil, 0), "any unknown part counts as maybe money")
        XCTAssertFalse(shows(0, 0, 0), "provably empty: gone")
    }
}
