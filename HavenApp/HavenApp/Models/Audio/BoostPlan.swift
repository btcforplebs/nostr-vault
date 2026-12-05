import Foundation

/// What a boost pays and says (F4 design §4e). Pure, so the sheet can show
/// the split before anything is sent.
///
/// - The amount is split like streaming sats (`ValueStreamLedger.shares`):
///   an app fee off the top, then the splits. Keysend-only recipients get
///   nothing and the sheet says so.
/// - Each recipient whose LNURL takes zaps (`allowsNostr`) and whose Nostr
///   key we know is **zapped**, with the message as the 9734 content.
///   Everyone else gets an LNURL-pay with the comment
///   `"Boost @12:34 · <episode>: <message>"`, cut to `commentAllowed`.
/// Android twin `data/audio/BoostPlan.kt`.
enum BoostPlan {
    typealias Recipient = ValueStreamLedger.Recipient

    struct Payment: Equatable {
        var recipient: Recipient
        var sats: Int64
    }

    static let presets: [Int64] = [100, 500, 1_000, 5_000]
    static let maxSats: Int64 = 1_000_000

    /// Whole sats per payable recipient, in the order given. Rounds down;
    /// a share under 1 sat is not sent.
    static func payments(sats: Int64, recipients: [Recipient]) -> [Payment] {
        guard sats > 0 else { return [] }
        let shares = ValueStreamLedger.shares(Double(sats) * 1000, recipients: recipients)
        var seen = Set<String>()
        return recipients.compactMap { r in
            guard seen.insert(r.address).inserted, let msat = shares[r.address] else { return nil }
            let whole = Int64(msat / 1000)
            return whole >= 1 ? Payment(recipient: r, sats: whole) : nil
        }
    }

    static func total(_ payments: [Payment]) -> Int64 { payments.reduce(0) { $0 + $1.sats } }

    /// Zap when the service takes zaps and we know who to name in `p`.
    static func zaps(_ recipient: Recipient, allowsNostr: Bool?) -> Bool {
        allowsNostr == true && (recipient.pubkey?.count ?? 0) == 64
    }

    /// "12:34", or "1:02:03" past the hour.
    static func timestamp(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.isFinite ? seconds : 0))
        let (h, m, sec) = (s / 3600, s / 60 % 60, s % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }

    /// The LUD-12 comment, cut to what the service allows (nil when it
    /// takes none).
    static func comment(at seconds: Double, episode: String, message: String, allowed: Int?) -> String? {
        guard let allowed, allowed > 0 else { return nil }
        let typed = ZapComment.content(message)
        var text = "Boost @\(timestamp(seconds)) · \(episode)"
        if !typed.isEmpty { text += ": " + typed }
        return String(text.prefix(allowed))
    }

    /// The fee line under the split.
    static func feeLine(cashu: Bool) -> String {
        cashu
            ? "Paid from your built-in wallet. The mint's fee is added on top and each payment is refused if it is over 10%."
            : "Paid with your NWC wallet, which adds its own routing fee."
    }

    /// Who gets nothing, for the line under the split.
    static func skipped(_ recipients: [Recipient], payments: [Payment]) -> [Recipient] {
        let paid = Set(payments.map(\.recipient.address))
        return recipients.filter { !$0.isFee && !paid.contains($0.address) }
    }
}
