import Foundation

/// What an invoice's card shows of its payment, in the feed and in Messages.
/// `state` and `failure` are the app's one record of it (`InvoicePayments`), so
/// every card for the same invoice says the same. Pure.
struct InvoiceCardPay: Equatable {
    /// The same words in every Nostr Vault app.
    static let unclearWords = "This may already be paid. Check your wallet's history. If it isn't there, ask for a new invoice."

    let state: InvoicePayState?
    /// Why the last try definitely didn't pay.
    let failure: String?
    let hasWallet: Bool
    let expired: Bool
    var noAmount = false

    var unclear: Bool { state == .unclear }
    var failed: Bool { state == nil && failure != nil }
    /// Crossed out: it lapsed, and it wasn't paid and isn't in doubt.
    var lapsed: Bool { expired && state != .paid && !unclear }
    var canPayNow: Bool { state == nil && hasWallet && !expired }

    /// The Pay button's words. Nil: no button, as this invoice may already be paid.
    var label: String? {
        switch state {
        case .paying: return "Paying…"
        case .paid: return "Paid"
        case .unclear: return nil
        case nil: return failed ? "Try again" : expired ? "Expired" : "Pay"
        }
    }

    var note: String? {
        if unclear { return Self.unclearWords }
        if failed { return failure }
        if state == .paid || expired { return nil }
        if !hasWallet { return "Connect a wallet in the Wallet tab to pay invoices here." }
        return noAmount ? "This invoice names no amount — your wallet decides, and may refuse it." : nil
    }
}
