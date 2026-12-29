import CryptoKit
import Foundation

/// Where paying one Lightning invoice stands. An invoice with no state can be paid.
enum InvoicePayState: String {
    /// The request is with a wallet and this app is waiting for the answer.
    case paying
    case paid
    /// The wallet didn't say paid or failed, so it may still pay.
    case unclear
}

/// Which invoices were paid or may have been, by payment hash. Pure rules;
/// `InvoicePayments` keeps the app's one copy and its file. The invoice text
/// is never in here, only the hash, the state and dates.
struct InvoicePayBook: Codable, Equatable {
    /// An entry stays until its invoice expires, and at least this long.
    static let keepAtLeast: TimeInterval = 30 * 86_400

    private struct Entry: Codable, Equatable {
        /// Kept as text: a state a newer version wrote reads as unclear.
        var state: String
        var at: Date
        var keepUntil: Date
    }

    private var entries: [String: Entry] = [:]

    /// The payment hash. An invoice whose hash can't be read (the wallet may
    /// still pay it) goes by a hash of its text.
    static func key(_ invoice: String) -> String {
        if let hash = Bolt11.paymentHash(invoice) { return hash }
        let text = invoice.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "text:" + SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func state(_ key: String) -> InvoicePayState? {
        entries[key].map { InvoicePayState(rawValue: $0.state) ?? .unclear }
    }

    mutating func begin(_ invoice: String, now: Date = Date()) {
        entries = entries.filter { $0.value.state == InvoicePayState.paying.rawValue || $0.value.keepUntil > now }
        let least = now.addingTimeInterval(Self.keepAtLeast)
        let expires = Bolt11.details(invoice)?.expiresAt ?? least
        entries[Self.key(invoice)] = Entry(state: InvoicePayState.paying.rawValue, at: now, keepUntil: max(least, expires))
    }

    /// How the payment ended. Nil: it definitely didn't happen, so the invoice can be paid again.
    mutating func end(_ key: String, _ state: InvoicePayState?, now: Date = Date()) {
        guard let state else { entries[key] = nil; return }
        entries[key]?.state = state.rawValue
        entries[key]?.at = now
    }

    /// Read back after a restart: whoever waited for these answers is gone, so they are unclear.
    func afterRestart() -> InvoicePayBook {
        var book = self
        for (key, entry) in entries where entry.state == InvoicePayState.paying.rawValue {
            book.entries[key]?.state = InvoicePayState.unclear.rawValue
        }
        return book
    }
}
