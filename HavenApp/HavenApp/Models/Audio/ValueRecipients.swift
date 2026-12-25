import Foundation

/// Who streaming sats and boosts pay (F4 design §4b, Tron M1). Pure.
///
/// - RSS show: the episode's `podcast:value` recipients (lightning
///   addresses; `node` recipients are kept so the screen can say they were
///   skipped).
/// - NIP-F4 show: the `lud16` of each **verified** host (their own
///   10064/10164 lists the show, R0), split evenly. Never the show key's own
///   kind 0: a leaked show key could edit it and take every payment while
///   the badge still shows.
/// - Song (36787): the people its own split names (`SongValueSplit`), each at
///   the `lud16` in their own kind 0; with no split, its author's `lud16`.
/// Android twin `service/audio/ValueRecipients.kt`.
enum ValueRecipients {
    typealias Recipient = ValueStreamLedger.Recipient

    static func forFeed(_ value: [PodcastValueRecipient]) -> [Recipient] {
        value.map { Recipient(name: $0.name, address: $0.address, split: $0.split, isFee: $0.isFee, type: $0.type) }
    }

    /// `lud16` maps a pubkey to the lightning address in its own kind 0.
    static func forNostrShow(show: String, verifiedHosts: [String], lud16: [String: String]) -> [Recipient] {
        let show = show.lowercased()
        var seen = Set<String>()
        return verifiedHosts.compactMap { raw in
            let host = raw.lowercased()
            guard host != show, seen.insert(host).inserted,
                  let address = lud16[host], address.contains("@") else { return nil }
            return Recipient(name: nil, address: address, split: 1, pubkey: host)
        }
    }

    static func forSong(authorLud16: String?, author: String? = nil) -> [Recipient] {
        guard let a = authorLud16, a.contains("@") else { return [] }
        return [Recipient(name: nil, address: a, split: 1, pubkey: author)]
    }

    /// A song by its own split, else its author alone. Someone whose lightning
    /// address isn't known stays in the list under their pubkey, which can't be
    /// paid: their part is not sent, and never goes to the others.
    static func forSong(tags: [[String]], author: String, lud16: [String: String], names: [String: String] = [:]) -> [Recipient] {
        guard let payees = SongValueSplit.payees(tags: tags) else {
            return forSong(authorLud16: lud16[author], author: author)
        }
        return payees.map { p in
            let address = lud16[p.pubkey].flatMap { $0.contains("@") ? $0 : nil }
            return Recipient(name: names[p.pubkey], address: address ?? p.pubkey, split: p.weight, pubkey: p.pubkey)
        }
    }

    /// Who to pay from now on: `fresh` once a profile that loaded late adds
    /// someone, else who is being paid already.
    static func updated(_ current: [Recipient], fresh: [Recipient]) -> [Recipient] {
        let (now, then) = (fresh.filter(\.payable).count, current.filter(\.payable).count)
        return now > then || (now == then && fresh.count > current.count) ? fresh : current
    }

    /// "2 of 3 recipients can be paid; Alice's node needs keysend."
    static func skippedLine(_ recipients: [Recipient]) -> String? {
        let skipped = recipients.filter { !$0.payable && !$0.isFee }
        guard !skipped.isEmpty else { return nil }
        let payable = recipients.filter { $0.payable && !$0.isFee }.count
        let total = recipients.filter { !$0.isFee }.count
        let names = skipped.map { $0.name ?? "One recipient" }.joined(separator: ", ")
        if skipped.allSatisfy(\.lacksAddress) {
            return "\(payable) of \(total) recipients can be paid; no lightning address found for \(names)."
        }
        return "\(payable) of \(total) recipients can be paid; \(names) needs keysend."
    }

    /// Why someone gets nothing of a boost, beside their name.
    static func skippedReason(_ r: Recipient) -> String {
        if r.payable { return "share under 1 sat" }
        return r.lacksAddress ? "no lightning address found" : "needs keysend"
    }
}
