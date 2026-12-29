import Foundation

/// `@Name` in a DM or group composer (Logen 12-03, the web's ChatMentions.jsx
/// + MentionPicker.jsx): picking someone in the `@` strip puts a readable
/// `@Name` in the box and remembers whose it is; Send turns each one still in
/// the text into `nostr:nprofile1…`. Deleting part of `@Name` leaves plain
/// text, which is sent as typed.
/// Android twin: ui/components/MessageMentionQuery.kt (still inserts nprofile).
struct ChatMentionTokens: Equatable {
    /// `@Name` (as in the box) → pubkey.
    private(set) var map: [String: String] = [:]

    var isEmpty: Bool { map.isEmpty }

    /// The label for `pubkey` and records it: `@Name`, or `@Name·abcd1234`
    /// when another person already has `@Name` (the web's uniqueToken).
    mutating func label(name: String?, pubkey: String) -> String {
        let clean = (name ?? "").replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        let base = "@" + (clean.isEmpty ? String(pubkey.prefix(8)) : clean)
        var candidate = base
        if let owner = map[candidate], owner != pubkey {
            candidate = "\(base)·\(pubkey.prefix(8))"
            var n = 2
            while let owner = map[candidate], owner != pubkey {
                candidate = "\(base)·\(pubkey.prefix(8))-\(n)"
                n += 1
            }
        }
        map[candidate] = pubkey
        return candidate
    }

    mutating func clear() { map = [:] }

    /// These and `other`'s together; nil when one label stands for two people.
    func adding(_ other: ChatMentionTokens) -> ChatMentionTokens? {
        guard other.map.allSatisfy({ map[$0.key] == nil || map[$0.key] == $0.value }) else { return nil }
        var both = self
        both.map.merge(other.map) { mine, _ in mine }
        return both
    }

    /// `text` with each label still in it as `nostr:nprofile1…` (with `relay`
    /// as its hint), and whose labels they were, in order. A label counts only
    /// as a whole word: after the start or a space, and not followed by a
    /// letter, digit, `_`, a `·` suffix or a `-2` suffix; longest first, so
    /// `@Al` never matches inside `@Alice`.
    func resolve(_ text: String, relay: String?) -> (content: String, pubkeys: [String]) {
        guard !map.isEmpty else { return (text, []) }
        let labels = map.keys.sorted { $0.count > $1.count }
        let alternatives = labels.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
        guard let regex = try? NSRegularExpression(pattern: #"(?<!\S)(?:"# + alternatives + #")(?![\p{L}\p{N}_·]|-\d)"#)
        else { return (text, []) }
        var out = ""
        var pubkeys: [String] = []
        var cursor = text.startIndex
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text), let pubkey = map[String(text[range])],
                  let profile = ChatMentionQuery.nprofile(pubkey, relay: relay) else { continue }
            out += text[cursor..<range.lowerBound]
            out += "nostr:" + profile
            cursor = range.upperBound
            if !pubkeys.contains(pubkey) { pubkeys.append(pubkey) }
        }
        out += text[cursor...]
        return (out, pubkeys)
    }
}
