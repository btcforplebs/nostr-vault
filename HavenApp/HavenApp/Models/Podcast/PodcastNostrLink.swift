import Foundation

/// Finds an npub a podcast feed names for its podcaster. No standard settles
/// this yet (design §2), so read these in order and stop at the first hit:
/// 1. `<podcast:socialInteract protocol="nostr" accountId|uri=…>` on the channel
/// 2. a `<podcast:person href>` that is a `nostr:npub…` or `njump.me/npub…` link
/// 3. an `npub1…` in `<itunes:owner>` or the channel description
///
/// Anyone can put any npub in their own feed, so the result is a claim the
/// feed makes ("linked by the feed"), never a verified link.
enum PodcastNostrLink {
    /// An npub is "npub1" plus 58 bech32 characters (32-byte key + checksum).
    private static let pattern = try! NSRegularExpression(
        pattern: "npub1[02-9ac-hj-np-z]{58}", options: [.caseInsensitive])

    static func npub(socialInteract: [String], personHrefs: [String],
                     ownerText: String, description: String?) -> String? {
        for s in socialInteract { if let n = first(in: s) { return n } }
        for h in personHrefs {
            let l = h.lowercased()
            guard l.hasPrefix("nostr:") || l.contains("njump.me/") else { continue }
            if let n = first(in: h) { return n }
        }
        if let n = first(in: ownerText) { return n }
        if let d = description, let n = first(in: d) { return n }
        return nil
    }

    /// The first well-formed npub in `text`, lowercased, checksum checked.
    static func first(in text: String) -> String? {
        let range = NSRange(text.startIndex..., in: text)
        for m in pattern.matches(in: text, range: range) {
            guard let r = Range(m.range, in: text) else { continue }
            let candidate = text[r].lowercased()
            if Bech32.hasValidChecksum(candidate) { return candidate }
        }
        return nil
    }
}
