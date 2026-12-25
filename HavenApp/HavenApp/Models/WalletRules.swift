import Foundation

/// The pure rules behind the Wallet screen and `WalletState` (plan
/// RESEARCH/NV_WALLET_ZAP_SETUP_PLAN_2026_12_10.md §2b-§2d). No app state,
/// so MediaLogicTests runs them as they are.
enum WalletRules {
    /// Connecting the first wallet turns the zap buttons on, once (Logen's
    /// suggested answer §4 Q1, Apple included). The one spot to flip.
    static let zapButtonsOnWithFirstWallet = true

    /// The largest one-tap zap the Wallet screen saves, in sats: a typo can't
    /// become a huge one-tap spend, and `sats * 1000` can't overflow.
    static let maxZapSats = 1_000_000

    /// A typed "Other" amount in sats, or nil when it is empty, zero or over
    /// `maxZapSats` (17 digits used to overflow the msats multiply and crash).
    static func zapSats(fromText text: String) -> Int? {
        let digits = text.filter(\.isASCII).filter(\.isNumber)
        guard !digits.isEmpty, digits.count <= String(maxZapSats).count,
              let sats = Int(digits), (1...maxZapSats).contains(sats) else { return nil }
        return sats
    }

    /// All the sats there will ever be. Past this a typed amount is a slip,
    /// and in msats it still fits an Int.
    static let maxInvoiceSats = 2_100_000_000_000_000

    /// A typed "Create Invoice" amount in msats, or nil when it is empty, zero
    /// or more than there is (17 digits overflowed the multiply and crashed).
    static func invoiceMsats(fromText text: String) -> Int? {
        guard let sats = Int(text), (1...maxInvoiceSats).contains(sats) else { return nil }
        return sats * 1000
    }

    /// One-tap zap presets on the Wallet screen, in sats.
    static let zapPresets = [21, 100, 500, 1_000]

    /// A new user's one-tap zap, in msats (§4 Q5). Saved values are kept:
    /// only a config without `defaultZapAmount` gets this.
    static let newUserDefaultZapMsats = 21_000

    /// Zap buttons show: there is a wallet to pay from, the user has the
    /// switch on, and the sign-in can sign the zap request.
    static func canZap(hasNWC: Bool, hasCashu: Bool, zapButtonsOn: Bool, canSign: Bool) -> Bool {
        (hasNWC || hasCashu) && zapButtonsOn && canSign
    }

    /// Which wallet pays: none without a wallet; the only one when there is
    /// one; with both, the saved choice (written as each wallet is added, so
    /// the one added last), NWC when nothing was saved.
    static func payer(hasNWC: Bool, hasCashu: Bool, stored: ZapWallet?) -> ZapWallet? {
        switch (hasNWC, hasCashu) {
        case (false, false): return nil
        case (true, false): return .nwc
        case (false, true): return .cashu
        case (true, true): return stored ?? .nwc
        }
    }

    /// The choice to save so `PayZapsWith` (what `ZapPayer` reads) matches
    /// `payer`; nil when the saved one is already right. With one wallet,
    /// a saved choice naming the other would make every zap fail.
    static func choiceToSave(hasNWC: Bool, hasCashu: Bool, stored: ZapWallet?) -> ZapWallet? {
        guard hasNWC != hasCashu else { return nil }
        let only: ZapWallet = hasNWC ? .nwc : .cashu
        return stored == only ? nil : only
    }

    /// The zap switch, stored in the old "Post buttons" text (key
    /// `postButtons`) so a ⚡️ typed there before carries over as on.
    static func zapButtonsOn(storedText: String) -> Bool {
        // The emoji keyboard sends ⚡️ (U+26A1 U+FE0F); a bare ⚡ counts too.
        storedText.unicodeScalars.contains("\u{26A1}")
    }

    static func storedText(zapButtonsOn: Bool) -> String { zapButtonsOn ? "⚡️" : "" }

    /// Whether adding a wallet turns the zap switch on now: only the first
    /// wallet, only once ever, so a later "off" stays off.
    static func turnsZapButtonsOn(hadWallet: Bool, autoOnDone: Bool,
                                  enabled: Bool = zapButtonsOnWithFirstWallet) -> Bool {
        enabled && !hadWallet && !autoOnDone
    }

    /// Whether to mark the auto-on as used without firing it: a wallet is
    /// already there (someone who upgraded with a link and zap buttons left
    /// off), so a later reconnect isn't their "first wallet".
    static func marksAutoOnDone(hasWallet: Bool, autoOnDone: Bool) -> Bool {
        hasWallet && !autoOnDone
    }

    /// The relay host an NWC link names, for the wallet card's title.
    static func nwcRelayHost(_ uri: String) -> String? {
        let trimmed = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let q = trimmed.firstIndex(of: "?"),
              let items = URLComponents(string: "x://h" + trimmed[q...])?.queryItems,
              let relay = items.first(where: { $0.name == "relay" })?.value,
              let host = URLComponents(string: relay)?.host, !host.isEmpty else { return nil }
        return host
    }

    /// A pasted link looks like NWC before it is tested against the wallet.
    static func looksLikeNWC(_ uri: String) -> Bool {
        let t = uri.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return t.hasPrefix("nostr+walletconnect:") && nwcRelayHost(t) != nil && t.contains("secret=")
    }

    // MARK: - NWC only (Logen 2026-12-11)

    /// Zeus on the App Store, as linked from Zeus's README (Logen 2026-12-13:
    /// Zeus replaces Minibits as the recommended wallet).
    static let zeusAppStoreURL = URL(string: "https://apps.apple.com/us/app/zeus-ln/id1456038895")!

    /// Whether a built-in Cashu wallet already on this device still shows,
    /// drain-only ("Move your sats out"). New ones can't be made any more.
    /// TEMPORARY: remove with the card once no one holds sats in one.
    /// Anything not provably empty shows: sats, sats held for a payment, a
    /// payment in flight, or a balance that couldn't be read. Never strand money.
    static func showsBuiltInWallet(total: UInt64?, reserved: UInt64?, inFlight: UInt64?) -> Bool {
        guard let total, let reserved, let inFlight else { return true }
        return total > 0 || reserved > 0 || inFlight > 0
    }
}
