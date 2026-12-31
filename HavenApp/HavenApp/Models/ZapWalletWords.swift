import Foundation

/// The wallet's own words on a zap pill, when it answered a zap with an error that may still
/// pay ("Zeus said: Rate limit exceeded"). Zeus sends its Cashu mint's HTTP error as the
/// NIP-47 message, so the readable part is pulled out of it
/// (RESEARCH/NV_ZAP_PILL_STUCK_2026_12_31.md).
enum ZapWalletWords {
    /// How long a pill with the wallet's words stays before it goes to "not confirmed".
    /// Only the pill: the receipt watch and the repeat guard keep their own times.
    static let pillWait: TimeInterval = 60

    /// The longest message shown; longer ones end in "…".
    static let maxLength = 60

    /// "Zeus said: Rate limit exceeded", or "Your wallet said: …" for another wallet.
    /// Nil when the message has nothing to show.
    static func line(app: WalletApp, message: String) -> String? {
        let words = short(message)
        guard !words.isEmpty else { return nil }
        return "\(app.name ?? "Your wallet") said: \(words)"
    }

    /// The readable part of a wallet error: a JSON `detail`, `message` or `error` inside it
    /// when there is one, without a leading NIP-47 code, trailing full stop or extra spaces.
    static func short(_ message: String) -> String {
        var text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if let inner = jsonWords(in: text) { text = inner }
        text = dropCode(text)
        text = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        while text.hasSuffix(".") { text.removeLast() }
        text = text.trimmingCharacters(in: .whitespaces)
        if text.count > maxLength {
            text = String(text.prefix(maxLength - 1)).trimmingCharacters(in: .whitespaces) + "…"
        }
        return text
    }

    /// `detail`, `message` or `error` of the first `{…}` in `text`.
    private static func jsonWords(in text: String) -> String? {
        guard let open = text.firstIndex(of: "{"), let close = text.lastIndex(of: "}"), open < close,
              let data = String(text[open...close]).data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        for key in ["detail", "message", "error"] {
            if let s = (obj[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { return s }
        }
        return nil
    }

    /// "INVALID_INVOICE: words" → "words".
    private static func dropCode(_ text: String) -> String {
        guard let colon = text.firstIndex(of: ":") else { return text }
        let head = text[..<colon]
        guard !head.isEmpty, head.allSatisfy({ $0.isUppercase || $0 == "_" }) else { return text }
        return text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces)
    }
}
