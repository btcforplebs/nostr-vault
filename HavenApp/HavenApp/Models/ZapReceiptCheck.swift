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

    /// One exact receipt. A relay can send anything under a real receipt's
    /// id, so an answer belongs to all of it, never to the id alone.
    struct Key: Hashable {
        let id, pubkey, content, sig: String
        let createdAt: Int64
        let kind: Int
        let tags: [[String]]

        init(_ receipt: NostrEvent) {
            (id, pubkey, content, sig) = (receipt.id, receipt.pubkey, receipt.content, receipt.sig)
            (createdAt, kind, tags) = (receipt.created_at, receipt.kind, receipt.tags)
        }
    }

    /// How many of `receipts` are not checked. One without an answer yet is
    /// not counted, unless it can be told from the receipt itself.
    static func notChecked(_ receipts: [NostrEvent], recipients: Set<String>, answers: [Key: Bool]) -> Int {
        receipts.filter {
            payee(of: $0.tags, recipients: recipients) == nil || !amountHolds($0.tags) || answers[Key($0)] == false
        }.count
    }

    /// Whether the amount shown is the one on the invoice. The zap request's
    /// amount is only what was asked for: a service that doesn't compare the
    /// two would sign a 1 sat payment as any zap.
    static func amountHolds(_ receiptTags: [[String]]) -> Bool {
        let invoice = receiptTags.first { $0.count >= 2 && $0[0] == "bolt11" }?[1]
        return LiveChat.zapAmountSats(receiptTags: receiptTags) == invoice.flatMap(LiveChat.satsFromBolt11) ?? 0
    }

    /// `held` with `receipt` added, nil when that changes nothing. Of two
    /// copies with one id, the one whose own signature holds stays, whichever
    /// came first; a repeat costs no check.
    static func adding(_ receipt: NostrEvent, to held: [NostrEvent], signatureHolds: (NostrEvent) -> Bool) -> [NostrEvent]? {
        guard let at = held.firstIndex(where: { $0.id == receipt.id }) else { return held + [receipt] }
        guard Key(held[at]) != Key(receipt), signatureHolds(receipt), !signatureHolds(held[at]) else { return nil }
        var kept = held
        kept[at] = receipt
        return kept
    }

    private static func person(in tags: [[String]]) -> String? {
        tags.first { $0.count >= 2 && $0[0] == "p" }?[1].lowercased()
    }
}
