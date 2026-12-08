import Foundation
import CryptoKit

// Which events on an NWC socket count as the wallet's answer, and what a
// pay_invoice answer proves. Pure rules, shared with MediaLogicTests. The
// signature check is passed in (the app uses NostrEventVerifier, which needs
// the Go engine).

enum NWCReply {
    /// A kind 23195 is our wallet's reply to request `requestId` only when the
    /// wallet key signed it and it tags our request. Anything else on the
    /// socket (another author, another request, a bad id or sig) is ignored.
    static func isReply(
        _ event: [String: Any],
        walletPubkey: String,
        requestId: String,
        sigValid: ([String: Any]) -> Bool
    ) -> Bool {
        guard (event["kind"] as? NSNumber)?.intValue == 23195,
              let author = event["pubkey"] as? String,
              author.lowercased() == walletPubkey.lowercased(),
              let tags = event["tags"] as? [[String]],
              tags.contains(where: { $0.count >= 2 && $0[0] == "e" && $0[1].lowercased() == requestId.lowercased() })
        else { return false }
        return sigValid(event)
    }

    /// True when `preimage` hashes to the invoice's payment hash: the only
    /// thing that proves this invoice was paid. An invoice whose hash can't be
    /// read proves nothing.
    static func preimageProvesPayment(_ preimage: String, invoice: String) -> Bool {
        guard let hash = Bolt11.paymentHash(invoice),
              let bytes = hexBytes(preimage.trimmingCharacters(in: .whitespaces)),
              bytes.count == 32 else { return false }
        let digest = SHA256.hash(data: Data(bytes)).map { String(format: "%02x", $0) }.joined()
        return digest == hash.lowercased()
    }

    /// What one pay_invoice reply comes to.
    enum PayAnswer: Equatable {
        /// Not our wallet's reply, or one we can't read: keep waiting.
        case ignore
        case paid(preimage: String)
        /// The wallet answered with a NIP-47 error. `code` is nil when it sent none.
        case walletError(code: String?, message: String)
        /// A reply that doesn't prove payment. The wallet may still pay.
        case unproven
    }

    /// Reads a pay_invoice reply. `decrypt` turns the event content into the
    /// JSON payload. Undecryptable or malformed replies are ignored, so the
    /// wait ends as "may still pay" rather than as a failure that invites a
    /// second payment.
    static func payAnswer(
        _ event: [String: Any],
        walletPubkey: String,
        requestId: String,
        invoice: String,
        sigValid: ([String: Any]) -> Bool,
        decrypt: (String) throws -> String
    ) -> PayAnswer {
        guard isReply(event, walletPubkey: walletPubkey, requestId: requestId, sigValid: sigValid),
              let content = event["content"] as? String,
              let plain = try? decrypt(content),
              let data = plain.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return .ignore }
        if let result = obj["result"] as? [String: Any],
           let preimage = (result["preimage"] as? String)?.trimmingCharacters(in: .whitespaces),
           !preimage.isEmpty {
            return preimageProvesPayment(preimage, invoice: invoice) ? .paid(preimage: preimage) : .unproven
        }
        if let err = obj["error"] as? [String: Any] {
            let code = (err["code"] as? String)?.trimmingCharacters(in: .whitespaces).uppercased()
            let message = err["message"] as? String ?? code ?? "Wallet error"
            return .walletError(code: (code?.isEmpty ?? true) ? nil : code, message: message)
        }
        return .unproven
    }

    /// NIP-47 error codes that mean the wallet did not and will not pay this
    /// request. Only these make a retry safe. INTERNAL, OTHER, NOT_FOUND, a
    /// missing code or one we don't know may hide a payment that's still
    /// going through, so they count as "may still pay".
    static let refusedCodes: Set<String> = [
        "PAYMENT_FAILED", "INSUFFICIENT_BALANCE", "QUOTA_EXCEEDED", "RATE_LIMITED",
        "RESTRICTED", "UNAUTHORIZED", "NOT_IMPLEMENTED", "UNSUPPORTED_ENCRYPTION",
    ]

    /// True when a pay_invoice error with this code proves nothing was paid.
    static func paymentRefused(code: String?) -> Bool {
        guard let code else { return false }
        return refusedCodes.contains(code.uppercased())
    }

    /// True when a pay_invoice error with this code may still settle: the
    /// opposite of `paymentRefused`, so a missing or unknown code counts as
    /// "may still pay" and never puts Send back.
    static func walletErrorMayStillSettle(code: String?) -> Bool {
        !paymentRefused(code: code)
    }

    private static func hexBytes(_ hex: String) -> [UInt8]? {
        let chars = Array(hex.utf8)
        guard chars.count % 2 == 0 else { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(chars.count / 2)
        var i = 0
        while i < chars.count {
            guard let hi = nibble(chars[i]), let lo = nibble(chars[i + 1]) else { return nil }
            out.append(hi << 4 | lo)
            i += 2
        }
        return out
    }

    private static func nibble(_ c: UInt8) -> UInt8? {
        switch c {
        case 48...57: return c - 48
        case 97...102: return c - 87
        case 65...70: return c - 55
        default: return nil
        }
    }
}

/// Search results come from third-party relays, which can send any event
/// under any author. Only events whose id and signature check out are used.
enum SearchEventGate {
    static func accepts(_ event: [String: Any], verify: ([String: Any]) -> Bool) -> Bool {
        verify(event)
    }
}
