import Foundation

// The Dashboard's zaps pill: sats zapped to you and sats you zapped, rolling
// last 24 hours. The counting rules, apart from relays and the wallet so they
// can be tested (MediaLogicTests). `DashboardZapsCounter` asks the relays;
// Android's twin is DashboardZaps.kt, web's is dashboard-zaps.js.

/// One zap on either side of the pill.
struct DashboardZap: Equatable, Identifiable {
    /// The payment hash; the invoice itself when it has none we can read.
    var key: String
    var sats: Int
    /// Epoch seconds.
    var at: Int
    /// Who zapped you (nil when anonymous), or who you zapped (nil when only
    /// the sent log knows about it: it keeps no names).
    var person: String?
    var postId: String?
    var comment: String?

    var id: String { key }
}

/// What one side of the pill knows.
enum DashboardZapSide: Equatable {
    case loading
    /// No source answered. Never shown as 0.
    case couldntCheck
    /// A source answered; an empty list is a real 0.
    case known([DashboardZap])

    var sats: Int? {
        guard case .known(let zaps) = self else { return nil }
        return zaps.reduce(0) { $0 + $1.sats }
    }

    var zaps: [DashboardZap] {
        guard case .known(let zaps) = self else { return [] }
        return zaps
    }
}

enum DashboardZaps {
    static let window: TimeInterval = 24 * 60 * 60

    /// What joins a zap across the sent log, receipts and wallet history.
    static func key(invoice: String) -> String {
        let invoice = invoice.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return Bolt11.paymentHash(invoice)?.lowercased() ?? invoice
    }

    /// A receipt whose zap request checks out, as web's `zapRequest` does: the
    /// request is signed, names the same payee as the receipt, is by the
    /// sender the receipt names, and asked for what the invoice charged.
    struct Checked: Equatable {
        var publisher: String
        var payee: String
        var zap: DashboardZap
        var sender: String
        var isAnonymous: Bool
    }

    static func checked(_ event: [String: Any], since: Int, isSignedRequest: (String) -> Bool) -> Checked? {
        guard (event["kind"] as? Int) == 9735,
              let publisher = event["pubkey"] as? String,
              let at = (event["created_at"] as? NSNumber)?.intValue, at >= since,
              let tags = event["tags"] as? [[String]],
              let receipt = ZapReceipt(tags: tags),
              let payee = value("p", in: tags)?.lowercased(),
              receipt.detail.recipientPubkey?.lowercased() == payee,
              case .sats(let sats) = Bolt11.amount(receipt.bolt11), sats > 0,
              let requestJSON = receipt.detail.requestJSON, isSignedRequest(requestJSON) else { return nil }
        let sender = receipt.detail.senderPubkey.lowercased()
        if let named = value("P", in: tags)?.lowercased(), named != sender { return nil }
        if let asked = requestAmountMsat(requestJSON), asked / 1000 != sats { return nil }
        return Checked(publisher: publisher.lowercased(), payee: payee,
                       zap: DashboardZap(key: receipt.paymentHash?.lowercased() ?? receipt.bolt11, sats: sats, at: at,
                                         person: nil, postId: receipt.detail.postId, comment: receipt.detail.comment),
                       sender: sender, isAnonymous: receipt.detail.isAnonymous)
    }

    /// Zaps to `me`: only receipts `publisher`, your own zap service, published.
    static func received(_ receipts: [Checked], me: String, publisher: String) -> [DashboardZap] {
        let me = me.lowercased(), publisher = publisher.lowercased()
        return once(receipts.filter { $0.payee == me && $0.publisher == publisher }.map {
            var zap = $0.zap
            zap.person = $0.isAnonymous ? nil : $0.sender
            return zap
        })
    }

    /// Zaps `me` sent that left a public receipt: the signed request is yours,
    /// and the publisher is the zap service of the person paid (`publishers`,
    /// by payee; one that could not be asked leaves its receipts out).
    static func sent(_ receipts: [Checked], me: String, publishers: [String: String]) -> [DashboardZap] {
        let me = me.lowercased()
        return once(receipts.filter {
            $0.sender == me && !$0.isAnonymous && publishers[$0.payee]?.lowercased() == $0.publisher
        }.map {
            var zap = $0.zap
            zap.person = $0.payee
            return zap
        })
    }

    /// Zaps in the wallet's history that are this account's: paid, and carrying
    /// a zap request signed by `me`. The wallet is shared by every account on
    /// the device, so an anonymous row, or one without a request, is nobody's.
    static func sent(wallet transactions: [WalletTransaction], me: String, since: Int,
                     isSignedRequest: (String) -> Bool) -> [DashboardZap] {
        let me = me.lowercased()
        return once(transactions.compactMap { tx -> DashboardZap? in
            let at = Int((tx.settledAt ?? tx.createdAt).timeIntervalSince1970)
            guard tx.direction == .outgoing, tx.state == .settled, at >= since, tx.amountSats > 0,
                  let zap = tx.zap, !zap.isAnonymous, zap.senderPubkey.lowercased() == me,
                  let json = zap.requestJSON, isSignedRequest(json),
                  let key = tx.paymentHash?.lowercased() ?? tx.invoice.map(Self.key(invoice:)) else { return nil }
            return DashboardZap(key: key, sats: tx.amountSats, at: at, person: zap.recipientPubkey,
                                postId: zap.postId, comment: zap.comment)
        })
    }

    /// "Sats you zapped" from its three sources, nil for one that didn't answer
    /// (still on its way counts as not answered). The log always answers, but
    /// it is a source only when it holds a zap from the window: with no relay,
    /// no wallet and an empty log, it is "Couldn't check", as on web.
    static func sentSide(log: [SentZap], wallet: [DashboardZap]?, receipts: [DashboardZap]?, since: Int) -> DashboardZapSide {
        guard receipts != nil || wallet != nil || log.contains(where: { $0.at >= since }) else { return .couldntCheck }
        return .known(sent(log: log, wallet: wallet ?? [], receipts: receipts ?? [], since: since))
    }

    /// One zap counts once. The log says what this device paid and when; the
    /// wallet and the receipts add who it was for, and zaps from elsewhere.
    static func sent(log: [SentZap], wallet: [DashboardZap], receipts: [DashboardZap], since: Int) -> [DashboardZap] {
        var byKey: [String: DashboardZap] = [:]
        for zap in receipts + wallet {
            guard var kept = byKey[zap.key] else { byKey[zap.key] = zap; continue }
            kept.person = kept.person ?? zap.person
            kept.postId = kept.postId ?? zap.postId
            kept.comment = kept.comment ?? zap.comment
            byKey[zap.key] = kept
        }
        for entry in log {
            let key = entry.paymentHash.lowercased()
            let other = byKey[key]
            byKey[key] = DashboardZap(key: key, sats: entry.sats, at: entry.at, person: other?.person,
                                      postId: other?.postId, comment: other?.comment)
        }
        return newestFirst(byKey.values.filter { $0.at >= since })
    }

    private static func once(_ zaps: [DashboardZap]) -> [DashboardZap] {
        var seen = Set<String>()
        return newestFirst(zaps.filter { seen.insert($0.key).inserted })
    }

    private static func newestFirst(_ zaps: [DashboardZap]) -> [DashboardZap] {
        zaps.sorted { $0.at != $1.at ? $0.at > $1.at : $0.key < $1.key }
    }

    private static func value(_ name: String, in tags: [[String]]) -> String? {
        tags.first { $0.count >= 2 && $0[0] == name && !$0[1].isEmpty }?[1]
    }

    private static func requestAmountMsat(_ json: String) -> Int? {
        guard let data = json.data(using: .utf8),
              let request = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tags = request["tags"] as? [[String]] else { return nil }
        return value("amount", in: tags).flatMap(Int.init)
    }
}

/// Where the pill's bolt sits. The pill is always full; the bolt is where the
/// two colours meet: to you / (to you + you zapped), measured from the left.
enum ZapPillMath {
    /// The smaller side never gets thinner than this, so it can be seen and tapped.
    static let minSide: CGFloat = 32
    /// With only one side, the bolt rests this far from the far end.
    static let endInset: CGFloat = 13

    /// `left` and `right` are the inner pill's ends. Nil sats (couldn't check,
    /// or still loading) and 0 and 0 put the bolt in the middle: never a ratio
    /// when a number is missing.
    static func boltX(received: Int?, sent: Int?, left: CGFloat, right: CGFloat) -> CGFloat {
        let mid = (left + right) / 2
        guard let received, let sent, received + sent > 0 else { return mid }
        if sent == 0 { return right - endInset }
        if received == 0 { return left + endInset }
        let x = left + (right - left) * CGFloat(received) / CGFloat(received + sent)
        guard right - left >= minSide * 2 else { return mid }
        return min(right - minSide, max(left + minSide, x))
    }
}
