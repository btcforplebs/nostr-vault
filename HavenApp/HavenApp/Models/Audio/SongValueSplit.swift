import Foundation

/// A song's own split for boosts and streaming sats: its NIP-57
/// `["zap", <pubkey>, <relay>, <weight>]` tags, read strictly because sats
/// are sent without asking again. One tag that can't be read makes the whole
/// split unusable, and the song's author is paid as before; nobody's part is
/// ever guessed or handed to the others. Pure. Android twin
/// `data/audio/SongValueSplit.kt`; both pass `song-split-cases.json`.
enum SongValueSplit {
    struct Payee: Equatable {
        var pubkey: String
        var weight: Int
    }

    /// The largest weight kept, once the weights are in lowest terms.
    static let maxWeight = 1_000_000_000

    /// What may stand around a pubkey or weight; the same few on Android.
    private static let blanks = CharacterSet(charactersIn: " \t\r\n")

    /// Who `tags` pay, in tag order, one per pubkey (a repeat adds its
    /// weight), or nil when there is no split to follow: no zap tag, one that
    /// can't be read, or nobody with a weight. With no weights at all everyone
    /// gets the same; when only some tags have one, the rest get nothing.
    static func payees(tags: [[String]]) -> [Payee]? {
        let zaps = tags.filter { $0.first == "zap" }
        var read: [(pubkey: String, weight: Int?)] = []
        for tag in zaps {
            guard tag.count >= 2, let pubkey = hexKey(tag[1]) else { return nil }
            let raw = tag.count >= 4 ? tag[3].trimmingCharacters(in: blanks) : ""
            if raw.isEmpty {
                read.append((pubkey, nil))
            } else {
                guard let weight = millionths(raw) else { return nil }
                read.append((pubkey, weight))
            }
        }
        let weighted = read.contains { $0.weight != nil }
        var out: [Payee] = []
        for r in read {
            let weight = weighted ? r.weight ?? 0 : 1
            guard weight > 0 else { continue }
            if let i = out.firstIndex(where: { $0.pubkey == r.pubkey }) {
                out[i].weight += weight
            } else {
                out.append(Payee(pubkey: r.pubkey, weight: weight))
            }
        }
        let divisor = out.reduce(0) { gcd($0, $1.weight) }
        guard divisor > 0 else { return nil }
        for i in out.indices { out[i].weight /= divisor }
        return out.allSatisfy { $0.weight <= maxWeight } ? out : nil
    }

    private static func hexKey(_ raw: String) -> String? {
        let key = raw.trimmingCharacters(in: blanks).lowercased()
        return key.utf8.count == 64 && key.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } ? key : nil
    }

    /// "2" or "33.3333" in millionths. Up to 9 digits, then up to 6 decimals; anything else is nil.
    private static func millionths(_ raw: String) -> Int? {
        let parts = raw.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        func digits(_ s: String, upTo most: Int) -> Bool {
            (1...most).contains(s.utf8.count) && s.utf8.allSatisfy { (48...57).contains($0) }
        }
        guard parts.count <= 2, digits(parts[0], upTo: 9), parts.count == 1 || digits(parts[1], upTo: 6) else { return nil }
        let decimals = parts.count == 2 ? parts[1] : ""
        return Int(parts[0] + decimals + String(repeating: "0", count: 6 - decimals.utf8.count))
    }

    private static func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
}
