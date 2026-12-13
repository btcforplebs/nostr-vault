import Foundation

/// Minibits sleeps when it's closed: a push from its server wakes it to answer
/// for at most 30 s, and iOS can delay that push. These are the waits and the
/// words that fit it (RESEARCH/NV_MINIBITS_NWC_FIT_2026_12_11.md §3, Logen
/// 2026-12-11 "3 yes"). Pure, so MediaLogicTests runs it as it is.
enum WalletAppRules {
    /// Minibits' only NWC relay.
    static let relayHost = "relay.minibits.cash"

    /// The connect test (`get_balance` on a pasted link). Minibits is in the
    /// background while the user pastes, so it has to be woken first.
    static let connectTestWait: TimeInterval = 45
    /// Balance, history and invoices: Minibits' 30 s wake window, plus a little.
    static let readWait: TimeInterval = 35

    /// The link is a Minibits one.
    static func isMinibits(_ uri: String) -> Bool {
        WalletRules.nwcRelayHost(uri)?.lowercased() == relayHost
    }

    /// The connect button while the link is tested.
    static func checkingLabel(_ uri: String) -> String {
        isMinibits(uri) ? "Waking up Minibits…" : "Checking…"
    }

    /// The connect test ran out of time. The link is not kept (Logen
    /// 2026-12-11: no saving a link that never answered).
    static func connectTimedOut(_ uri: String) -> String {
        isMinibits(uri)
            ? "Minibits didn't answer, so the link wasn't saved. Open Minibits and try again."
            : "Your wallet didn't answer, so the link wasn't saved. Open your wallet app and try again."
    }

    /// A balance or history read ran out of time. The last balance stays on screen.
    /// The Mac has no pull to refresh, and Minibits runs on the phone.
    static func readTimedOut(_ uri: String, onPhone: Bool = isPhoneBuild) -> String {
        switch (isMinibits(uri), onPhone) {
        case (true, true): return "Minibits didn't answer. Open Minibits, then pull to refresh."
        case (true, false): return "Minibits didn't answer. Open Minibits on your phone, then refresh."
        case (false, true): return "Your wallet didn't answer. Open your wallet app, then pull to refresh."
        case (false, false): return "Your wallet didn't answer. Open your wallet app, then refresh."
        }
    }

    #if os(iOS)
    static let isPhoneBuild = true
    #else
    static let isPhoneBuild = false
    #endif

    /// Under the balance: Minibits' `get_balance` is its largest single-mint
    /// balance, not the total its own screen shows.
    static func spendableNote(_ uri: String) -> String? {
        isMinibits(uri) ? "Minibits shares what one mint can pay." : nil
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
        /// Minibits never replied and nothing paid it: its request was lost
        /// (the push never woke it, it's ephemeral), so nothing will pay it now.
        case neverReceived
        /// Some answer came, or it isn't Minibits: can't say it wasn't paid.
        case unconfirmed
    }

    static func unansweredZapEnd(walletReplied: Bool, uri: String) -> UnansweredZapEnd {
        (!walletReplied && isMinibits(uri)) ? .neverReceived : .unconfirmed
    }

    static let neverReceivedMessage = "Minibits never got this zap. Open Minibits and zap again."

    /// NIP-47 `pay_invoice` metadata carrying the zap request, as Minibits
    /// keeps it (NwcStore.ts:346-351): `{"nostr": <the 9734 JSON>}`. It has to
    /// be the exact string sent to the LNURL callback, or the description-hash
    /// check drops it.
    static func payMetadata(zapRequestJSON: String?) -> [String: String]? {
        guard let zapRequestJSON, !zapRequestJSON.isEmpty else { return nil }
        return ["nostr": zapRequestJSON]
    }
}
