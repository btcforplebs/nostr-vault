import Foundation

/// `@` suggestions in a DM or group composer: the `@word` being typed, the
/// chat's members who match it, and the text once one is picked, with the
/// `@word` replaced by `nostr:nprofile1…` (Logen asked for nprofile; the
/// feed composer still writes npub).
///
/// Candidates are the chat's members only: mentioning someone outside a DM
/// cannot reach them, since the message is only sealed to its members.
/// A group message also gets a `p` tag per person it mentions
/// (`GroupFrames.chatTags(_:mentioning:me:)`); a DM never does, because
/// NIP-17 makes the set of `p` tags the room, so a new one would move the
/// message into another conversation.
/// Android twin: ui/screens/compose/MentionSuggestions.kt (spec §2).
enum ChatMentionQuery {
    /// The `@word` the caret is in: where it starts and ends (character
    /// offsets in `text`) and the word after `@`.
    struct Token: Equatable {
        let start: Int
        let end: Int
        let query: String
    }

    static let maxShown = 8

    /// The `@word` at the caret after an edit from `old` to `new`, or nil.
    /// The caret is where the two texts stop agreeing from the end (a
    /// SwiftUI TextField does not report its caret). The `@` must start a
    /// word, so `name@host` does not open suggestions.
    static func token(old: String, new: String) -> Token? {
        // No @ at all: nothing to find, and no need to walk both texts.
        guard new.contains("@") else { return nil }
        let chars = Array(new)
        let caret = caretOffset(old: Array(old), new: chars)
        var i = caret
        while i > 0 {
            let ch = chars[i - 1]
            if ch == "@" {
                if i - 1 > 0, !chars[i - 2].isWhitespace { return nil }
                return Token(start: i - 1, end: caret, query: String(chars[i..<caret]))
            }
            if ch.isWhitespace { return nil }
            i -= 1
        }
        return nil
    }

    static func caretOffset(old: [Character], new: [Character]) -> Int {
        let maxLen = min(old.count, new.count)
        var prefix = 0
        while prefix < maxLen && old[prefix] == new[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < maxLen - prefix && old[old.count - 1 - suffix] == new[new.count - 1 - suffix] { suffix += 1 }
        return new.count - suffix
    }

    /// The members whose name matches `query`, best first: a name that starts
    /// with it, then one with a word that does, then one that contains it.
    /// An empty query lists everyone. Never yourself.
    static func suggestions(_ query: String, members: [(pubkey: String, name: String)], me: String) -> [String] {
        let q = query.lowercased()
        let others = members.filter { $0.pubkey.lowercased() != me.lowercased() }
        func rank(_ name: String) -> Int? {
            let n = name.lowercased()
            if q.isEmpty || n.hasPrefix(q) { return 0 }
            if n.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: { $0.hasPrefix(q) }) { return 1 }
            if n.contains(q) { return 2 }
            return nil
        }
        var ranked: [(pubkey: String, name: String, rank: Int)] = []
        for m in others {
            if let r = rank(m.name) { ranked.append((m.pubkey, m.name.lowercased(), r)) }
        }
        ranked.sort { a, b in a.rank != b.rank ? a.rank < b.rank : a.name < b.name }
        var seen = Set<String>()
        var out: [String] = []
        for m in ranked where out.count < maxShown && seen.insert(m.pubkey).inserted {
            out.append(m.pubkey)
        }
        return out
    }

    /// `text` with the token replaced by `label` and a space (ChatMentionTokens' `@Name`).
    static func insert(_ token: Token, label: String, into text: String) -> String? {
        var chars = Array(text)
        guard token.start >= 0, token.end <= chars.count, token.start <= token.end else { return nil }
        chars.replaceSubrange(token.start..<token.end, with: Array(label + " "))
        return String(chars)
    }

    /// `text` with the token replaced by `nostr:<nprofile> ` (a space after,
    /// so typing goes on).
    static func insert(_ token: Token, pubkey: String, relay: String?, into text: String) -> String? {
        guard let profile = nprofile(pubkey, relay: relay) else { return nil }
        var chars = Array(text)
        guard token.start >= 0, token.end <= chars.count, token.start <= token.end else { return nil }
        chars.replaceSubrange(token.start..<token.end, with: Array("nostr:\(profile) "))
        return String(chars)
    }

    /// NIP-19 nprofile: the pubkey, and the relay hint when there is one.
    static func nprofile(_ pubkey: String, relay: String?) -> String? {
        guard let key = Bech32.hexToData(pubkey), key.count == 32 else { return nil }
        var tlv = Bech32.encodeTLV(type: 0, data: key)
        if let relay, !relay.isEmpty { tlv += Bech32.encodeTLV(type: 1, data: Data(relay.utf8)) }
        return Bech32.encode(hrp: "nprofile", data: tlv)
    }
}
