import Foundation

/// Whether a zap receipt (kind 9735) is known to be real. Anyone can publish
/// one with any amount, so it counts as checked only when the wallet service
/// of the person it paid signed it. One that isn't, or whose service can't be
/// asked, may still be real (they may have changed wallets): it is shown, and
/// marked "not checked".
enum ZapReceiptCheck {
    /// Who a zap on a note may pay: its author, or anyone its `zap` tags
    /// split zaps with. Without this a receipt naming somebody else's wallet
    /// service would count as checked on your note.
    static func recipients(author: String, tags: [[String]]) -> Set<String> {
        Set([author.lowercased()] + tags.filter { $0.count >= 2 && $0[0] == "zap" }.map { $0[1].lowercased() })
    }

    /// The one it paid, when that is one of `recipients` and the zap request
    /// inside names the same person; nil when it can't be a zap on this note.
    static func payee(of receiptTags: [[String]], recipients: Set<String>) -> String? {
        guard let payee = person(in: receiptTags), recipients.contains(payee),
              let request = LiveChat.zapRequest(from: receiptTags), person(in: request.tags) == payee else { return nil }
        return payee
    }

    /// `service`: the key the payee's wallet service signs receipts with, nil
    /// when it couldn't be asked or names none. `signaturesHold`: the
    /// receipt's own and the zap request's inside it.
    static func isChecked(signedBy publisher: String, service: String?, signaturesHold: Bool) -> Bool {
        guard signaturesHold, let service, !service.isEmpty else { return false }
        return publisher.lowercased() == service.lowercased()
    }

    /// What a row says about its receipts; nil when every one is checked.
    static func label(notChecked: Int, of total: Int) -> String? {
        guard notChecked > 0 else { return nil }
        return notChecked >= total ? "not checked" : "\(notChecked) not checked"
    }

    private static func person(in tags: [[String]]) -> String? {
        tags.first { $0.count >= 2 && $0[0] == "p" }?[1].lowercased()
    }
}
