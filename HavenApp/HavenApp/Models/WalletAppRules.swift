import Foundation

/// Which wallet app answers the NWC link. Zeus can't be told from its link
/// (any relay), so it is the button the link was pasted with; Minibits is its
/// relay (RESEARCH/NV_ZEUS_NWC_FIT_2026_12_13.md §3).
enum WalletApp: String, Equatable {
    case zeus, minibits, other

    /// The wallet's name in sentences, nil for any other wallet.
    var name: String? {
        switch self {
        case .zeus: return "Zeus"
        case .minibits: return "Minibits"
        case .other: return nil
        }
    }
}

/// The waits and the words for each wallet app. Zeus (recommended, Logen
/// 2026-12-13) stays running in the background and answers in seconds, but
/// not once swiped away; Minibits sleeps until its push wakes it for 30 s.
/// Links made with Minibits keep its words (Logen 2026-12-13, default 1).
/// Pure, so MediaLogicTests runs it as it is.
enum WalletAppRules {
    /// Minibits' only NWC relay.
    static let relayHost = "relay.minibits.cash"

    /// The connect test (`get_balance` on a pasted link). Zeus answers in a
    /// few seconds; the 45 s is for a sleeping Minibits and a slow relay.
    static let connectTestWait: TimeInterval = 45
    /// Balance, history and invoices: Minibits' 30 s wake window, plus a little.
    static let readWait: TimeInterval = 35

    /// The link is a Minibits one.
    static func isMinibits(_ uri: String) -> Bool {
        WalletRules.nwcRelayHost(uri)?.lowercased() == relayHost
    }

    /// The app behind a link: the paste button's tag wins for Zeus, a
    /// Minibits relay is Minibits, anything else is the tag or "other".
    static func app(uri: String, tag: WalletApp?) -> WalletApp {
        if tag == .zeus { return .zeus }
        if isMinibits(uri) { return .minibits }
        return tag ?? .other
    }

    /// The connect button while the link is tested.
    static func checkingLabel(_ app: WalletApp) -> String {
        switch app {
        case .zeus: return "Checking Zeus…"
        case .minibits: return "Waking up Minibits…"
        case .other: return "Checking…"
        }
    }

    /// The connect test ran out of time. The link is not kept (Logen
    /// 2026-12-11: no saving a link that never answered).
    static func connectTimedOut(_ app: WalletApp, onPhone: Bool = isPhoneBuild) -> String {
        switch app {
        case .zeus:
            return onPhone
                ? "Zeus didn't answer, so the link wasn't saved. Open Zeus, leave it in the background (don't swipe it away), and try again."
                : "Zeus didn't answer, so the link wasn't saved. Open Zeus on your phone, leave it in the background (don't swipe it away), and try again."
        case .minibits:
            return "Minibits didn't answer, so the link wasn't saved. Open Minibits and try again."
        case .other:
            return "Your wallet didn't answer, so the link wasn't saved. Open your wallet app and try again."
        }
    }

    /// A balance or history read ran out of time. The last balance stays on screen.
    /// The Mac has no pull to refresh, and Zeus and Minibits run on the phone.
    static func readTimedOut(_ app: WalletApp, onPhone: Bool = isPhoneBuild) -> String {
        switch (app.name, onPhone) {
        case (let name?, true): return "\(name) didn't answer. Open \(name), then pull to refresh."
        case (let name?, false): return "\(name) didn't answer. Open \(name) on your phone, then refresh."
        case (nil, true): return "Your wallet didn't answer. Open your wallet app, then pull to refresh."
        case (nil, false): return "Your wallet didn't answer. Open your wallet app, then refresh."
        }
    }

    #if os(iOS)
    static let isPhoneBuild = true
    #else
    static let isPhoneBuild = false
    #endif

    /// Under the balance: what `get_balance` really is for this app. Zeus
    /// answers with the budget left, Minibits with its largest single mint.
    static func spendableNote(_ app: WalletApp) -> String? {
        switch app {
        case .zeus: return "Zeus shares what's left of the budget you gave Nostr Vault."
        case .minibits: return "Minibits shares what one mint can pay."
        case .other: return nil
        }
    }

    /// Zeus answers RESTRICTED once a connection expires (1 week by default)
    /// and UNAUTHORIZED once it is deleted (Z1). Other wallets use them for
    /// "this link can't do that", so only Zeus gets these words.
    static func expiredConnection(code: String?, app: WalletApp) -> String? {
        guard app == .zeus, let code, ["RESTRICTED", "UNAUTHORIZED"].contains(code) else { return nil }
        return "Your Zeus connection expired or was deleted. Make a new one in Zeus and paste it."
    }

    /// "as of 4 min ago" for a balance kept on screen after a failed read.
    static func balanceAge(since: Date, now: Date = Date()) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(since)))
        switch seconds {
        case ..<60: return "as of just now"
        case ..<3600: return "as of \(seconds / 60) min ago"
        case ..<86_400: return "as of \(seconds / 3600) h ago"
        default: return "as of \(seconds / 86_400) d ago"
        }
    }

    /// How a zap the wallet never answered for ends, once `ZapWait.receipt`
    /// passes with no receipt either.
    enum UnansweredZapEnd: Equatable {
        /// Zeus or Minibits never replied and nothing paid it: its request was
        /// lost (the app was asleep or swiped away, and requests are
        /// ephemeral), so nothing will pay it now.
        case neverReceived(WalletApp)
        /// Some answer came, or it's another wallet: can't say it wasn't paid.
        case unconfirmed
    }

    static func unansweredZapEnd(walletReplied: Bool, app: WalletApp) -> UnansweredZapEnd {
        (!walletReplied && app != .other) ? .neverReceived(app) : .unconfirmed
    }

    /// The pill for a zap the wallet app never got.
    static func neverReceivedTitle(_ app: WalletApp) -> String {
        "\(app.name ?? "Your wallet") never got this zap"
    }

    static func neverReceivedMessage(_ app: WalletApp) -> String {
        "\(neverReceivedTitle(app)). Open \(app.name ?? "your wallet app") and zap again."
    }

    /// NIP-47 `pay_invoice` metadata carrying the zap request, as Minibits
    /// keeps it (NwcStore.ts:346-351): `{"nostr": <the 9734 JSON>}`. It has to
    /// be the exact string sent to the LNURL callback, or the description-hash
    /// check drops it. Zeus ignores it; it's harmless.
    static func payMetadata(zapRequestJSON: String?) -> [String: String]? {
        guard let zapRequestJSON, !zapRequestJSON.isEmpty else { return nil }
        return ["nostr": zapRequestJSON]
    }
}
