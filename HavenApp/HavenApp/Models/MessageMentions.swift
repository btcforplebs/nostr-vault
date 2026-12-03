import Foundation

/// `nostr:npub1…` / `nostr:nprofile1…` in a DM or group message, shown as a
/// tappable `@Name`.
///
/// Only names we already hold are used: a private message must not make the
/// app fetch anything (the web keeps the same rule, `NoteText.jsx` `dm`), so
/// a person we have no profile for reads as a short stub, `@npub1abcdefg…`.
/// The caller passes the names it knows (`names(in:lookup:)`), which also lets
/// a bubble see that a name arrived and draw again.
///
/// Each mention links to `nostr:<bech32>`; the bubble turns a tap on it into
/// that person's profile. The rest of the text gets links as in a bio
/// (`ProfileBioLinks`): no markdown is read.
/// Android twin: ui/components/NostrMentions.kt + NostrContentText.kt.
enum MessageMentions {
    struct Mention: Equatable {
        let range: Range<String.Index>
        /// As written, without `nostr:`.
        let bech32: String
        let pubkey: String
    }

    private static let regex = try! NSRegularExpression(
        pattern: #"nostr:((?:npub1|nprofile1)[02-9ac-hj-np-z]+)"#, options: .caseInsensitive)

    /// Every mention that decodes to a pubkey, in order.
    static func mentions(in text: String) -> [Mention] {
        guard text.range(of: "nostr:", options: .caseInsensitive) != nil else { return [] }
        let whole = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: whole).compactMap { match in
            guard let range = Range(match.range, in: text),
                  let idRange = Range(match.range(at: 1), in: text) else { return nil }
            let bech32 = String(text[idRange])
            guard let pubkey = QuoteReference.profilePubkey(fromBech32: bech32) else { return nil }
            return Mention(range: range, bech32: bech32, pubkey: pubkey)
        }
    }

    /// The names already known for the people the text mentions (pubkey → name).
    static func names(in text: String, lookup: (String) -> String?) -> [String: String] {
        var out: [String: String] = [:]
        for m in mentions(in: text) where out[m.pubkey] == nil {
            if let name = lookup(m.pubkey), !name.isEmpty { out[m.pubkey] = name }
        }
        return out
    }

    /// `@Name`, or the stub when the name is not known.
    static func label(_ m: Mention, names: [String: String]) -> String {
        if let name = names[m.pubkey] { return "@" + name }
        return "@" + m.bech32.prefix(12) + "…"
    }

    /// The text with each mention as `@Name` linked to its profile, and the
    /// other links marked as in a bio.
    static func attributed(_ text: String, names: [String: String]) -> AttributedString {
        let found = mentions(in: text)
        guard !found.isEmpty else { return ProfileBioLinks.attributed(text) }
        var out = AttributedString()
        var cursor = text.startIndex
        for m in found {
            out += ProfileBioLinks.attributed(String(text[cursor..<m.range.lowerBound]))
            var name = AttributedString(label(m, names: names))
            name.link = URL(string: "nostr:" + m.bech32)
            name.inlinePresentationIntent = .stronglyEmphasized
            out += name
            cursor = m.range.upperBound
        }
        out += ProfileBioLinks.attributed(String(text[cursor...]))
        return out
    }

    /// The text with each mention as `@Name` (inbox previews).
    static func plain(_ text: String, names: [String: String]) -> String {
        let found = mentions(in: text)
        guard !found.isEmpty else { return text }
        var out = ""
        var cursor = text.startIndex
        for m in found {
            out += text[cursor..<m.range.lowerBound]
            out += label(m, names: names)
            cursor = m.range.upperBound
        }
        out += text[cursor...]
        return out
    }

    /// The pubkey a tapped `nostr:` link names, or nil for any other link.
    static func profile(from url: URL) -> String? {
        guard url.scheme?.lowercased() == "nostr" else { return nil }
        let id = url.absoluteString.dropFirst("nostr:".count)
        return QuoteReference.profilePubkey(fromBech32: String(id))
    }
}
