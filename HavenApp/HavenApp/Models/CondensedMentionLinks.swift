import Foundation

/// The condensed line's body with each `nostr:npub1…` / `nostr:nprofile1…`
/// mention shown as its `@name` and carrying a `nostr:` link, so a tap on the
/// name opens that profile without expanding the line first.
///
/// Everything else stays plain text: no markdown, no bold, so the line looks
/// as it did apart from the link tint.
enum CondensedMentionLinks {
    static let mentionRegex = try! NSRegularExpression(pattern: "nostr:((?:npub1|nprofile1)[a-z0-9]+)")

    /// `text` with every mention replaced by `label(bech32)`. Only a mention
    /// that decodes to a real pubkey gets a link: the tap handler resolves the
    /// same bech32, so the name shown and the profile opened cannot disagree.
    static func linked(_ text: String, label: (String) -> String) -> AttributedString {
        let ns = text as NSString
        var out = AttributedString()
        var cursor = 0
        for match in mentionRegex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += AttributedString(ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)))
            let value = ns.substring(with: match.range(at: 1))
            var run = AttributedString(label(value))
            if QuoteReference.profilePubkey(fromBech32: value) != nil, let url = URL(string: "nostr:" + value) {
                run.link = url
            }
            out += run
            cursor = NSMaxRange(match.range)
        }
        out += AttributedString(ns.substring(from: cursor))
        return out
    }
}
