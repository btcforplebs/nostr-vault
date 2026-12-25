import Foundation

/// Split zaps on a song (NIP-57 Appendix G): `["zap", <pubkey hex>, <relay>, <weight>]`
/// tags name who a zap is shared with and in what proportion. Read when
/// zapping a song (row and Now Playing), written by the Song publish form.
/// No tags: the song's signer gets it all, as before.
///
/// Kept free of SwiftUI so `MediaLogicTests` can compile it.
enum SongZapSplit {
    struct Recipient: Equatable, Hashable, Sendable {
        var pubkey: String
        var relay: String? = nil
        var weight: Int
    }

    /// One recipient's part of a zap.
    struct Share: Equatable, Sendable {
        var recipient: Recipient
        var sats: Int
    }

    /// Heaviest weight one tag may carry; keeps a typo from overflowing.
    static let maxWeight = 1_000_000

    /// The recipients a song's tags name, in tag order, one per pubkey (a
    /// repeat adds its weight). When any tag carries a weight, tags without
    /// one are left out (Appendix G); when none do, all share equally. A
    /// zero weight is left out. None at all: the `author` alone.
    static func recipients(tags: [[String]], author: String) -> [Recipient] {
        var parsed: [(pubkey: String, relay: String?, weight: Int?)] = []
        for tag in tags where tag.first == "zap" && tag.count >= 2 {
            let pubkey = tag[1].lowercased()
            guard pubkey.count == 64, pubkey.allSatisfy(\.isHexDigit) else { continue }
            let relay = tag.count >= 3 && !tag[2].isEmpty ? tag[2] : nil
            let weight = tag.count >= 4 ? Int(tag[3].trimmingCharacters(in: .whitespaces)) : nil
            parsed.append((pubkey, relay, weight.map { min(max($0, 0), maxWeight) }))
        }
        let weighted = parsed.contains { $0.weight != nil }
        var order: [String] = []
        var byKey: [String: Recipient] = [:]
        for p in parsed {
            let weight = weighted ? (p.weight ?? 0) : 1
            guard weight > 0 else { continue }
            if var have = byKey[p.pubkey] {
                have.weight = min(have.weight + weight, maxWeight)
                if have.relay == nil { have.relay = p.relay }
                byKey[p.pubkey] = have
            } else {
                order.append(p.pubkey)
                byKey[p.pubkey] = Recipient(pubkey: p.pubkey, relay: p.relay, weight: weight)
            }
        }
        let out = order.compactMap { byKey[$0] }
        return out.isEmpty ? [Recipient(pubkey: author.lowercased(), relay: nil, weight: 1)] : out
    }

    /// True when the zap goes to anyone other than the signer alone.
    static func isSplit(_ recipients: [Recipient], author: String) -> Bool {
        !(recipients.count == 1 && recipients[0].pubkey == author.lowercased())
    }

    /// `total` sats split by weight, whole sats only: each gets the floor of
    /// its part, then the leftover sats go one each to the largest
    /// remainders (ties to the earlier tag). Sums to `total` exactly.
    /// A recipient whose part rounds to 0 is listed with 0 (nothing sent).
    static func shares(_ recipients: [Recipient], total: Int) -> [Share] {
        let weightSum = recipients.reduce(0) { $0 + $1.weight }
        guard total > 0, weightSum > 0 else { return recipients.map { Share(recipient: $0, sats: 0) } }
        // Full width: a very long typed amount times its weight doesn't fit an Int.
        let parts = recipients.map { weightSum.dividingFullWidth(total.multipliedFullWidth(by: $0.weight)) }
        var sats = parts.map(\.quotient)
        let remainders = parts.enumerated().map { (index: $0.offset, rem: $0.element.remainder) }
        var left = total - sats.reduce(0, +)
        for r in remainders.sorted(by: { $0.rem != $1.rem ? $0.rem > $1.rem : $0.index < $1.index }) where left > 0 {
            sats[r.index] += 1
            left -= 1
        }
        return zip(recipients, sats).map { Share(recipient: $0, sats: $1) }
    }

    /// Whole percent of each recipient, for "who gets what".
    static func percent(_ recipient: Recipient, of recipients: [Recipient]) -> Int {
        let sum = recipients.reduce(0) { $0 + $1.weight }
        guard sum > 0 else { return 0 }
        return Int((Double(recipient.weight) / Double(sum) * 100).rounded())
    }

    /// The `zap` tags for a song, in order. Empty or only the author: no tags
    /// (the signer gets it all without them).
    static func tags(_ recipients: [Recipient], author: String) -> [[String]] {
        guard isSplit(recipients, author: author) else { return [] }
        return recipients.filter { $0.weight > 0 }.map { ["zap", $0.pubkey, $0.relay ?? "", String($0.weight)] }
    }
}
