import Foundation

/// "Open Zeus" for a payment Zeus hasn't answered (Logen 2026-12-13): Zeus
/// answers NWC only while it runs, and NWC requests are ephemeral, so one sent
/// while Zeus is closed is never seen. After `offerAfter` with no reply the
/// pill offers to open Zeus; back in the app, the same signed request (same
/// event id, same invoice) goes out again, only if nothing answered it.
/// Pure, so MediaLogicTests runs it as it is. Android twin: Tao, nv-android.
enum ZeusWakeRules {
    /// From `pay_invoice` sent to the pill. Zeus in the background answers in
    /// a second or two, so 5 s of silence means it isn't running.
    static let offerAfter: TimeInterval = 5
    /// After the request goes out again on return. Zeus is open by then.
    static let afterReturn: TimeInterval = 30
    /// After a second copy went out, how long a refusal waits for proof that
    /// the first copy paid (Android: `ERROR_HOLD_MS`).
    static let refusalHold: TimeInterval = 10

    /// Words shared byte for byte with Android.
    static let waitingText = "Waiting for Zeus…"
    static let openTitle = "Open Zeus"
    /// Opens the app; Zeus registers `zeusln:`.
    static let openURL = "zeusln:"

    /// Only a link pasted with "Paste link from Zeus" gets the pill.
    static func offers(app: WalletApp) -> Bool { app == .zeus }

    /// Back in the app: send the request again only when it went out and
    /// nothing answered it. Never a new request: the same signed event, so a
    /// Zeus that did get the first one sees the same id, and the invoice can
    /// only be paid once.
    static func resendsOnReturn(sent: Bool, answered: Bool) -> Bool { sent && !answered }

    /// Whether a refusal, from the wallet or from Zeus's door, proves nothing
    /// was paid. Only while one copy of the request is out: a refusal can be
    /// about the second copy while the first is still paying.
    static func refusalIsFinal(copiesSent: Int) -> Bool { copiesSent < 2 }

    /// While the person is away (in Zeus), neither the reply timer nor the
    /// socket dropping ends the wait; the return decides. A Mac left in the
    /// background stops holding once the zap's receipt wait is over.
    static func waitEnds(away: Bool, waited: TimeInterval = 0) -> Bool { !away || waited >= ZapWait.receipt }
}
