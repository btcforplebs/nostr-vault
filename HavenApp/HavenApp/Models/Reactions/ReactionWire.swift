import Foundation

/// The two ways a reaction travels (voice room plan §5/§5b):
/// - **Room** (private): a LiveKit data message, reliable, topic
///   `nostr.reaction`, payload `{"t":"react","e":"🔥","n":"<nonce>"}` plus
///   `custom` `{shortcode, url, set?}` for a NIP-30 emoji (then `e` is
///   `:shortcode:`), per NIP-29 "Reactions in AV spaces"
///   (https://github.com/btcforplebs/nips/pull/1, edufeed's format). Nothing
///   is stored. The sender is the packet's LiveKit identity, never the payload.
///   Read too: `edufeed.call` (same payload) and our old `nv.reaction`
///   (`{"e":"<emoji>"}`, at most 64 bytes), so older apps still show.
/// - **Stream** (public): kind 7, content = the emoji, tags
///   `["a", <30311 address>, <relay>]`, `["p", <host>]`, `["k", "30311"]`, read
///   with its own filter `{kinds:[7], "#a":[address], since: now-60, limit: 50}`,
///   never mixed into the chat's REQ. Plain signed, no proof of work.
/// Web: net/voice-reactions.js + readers/live-reactions.js. Android twin:
/// data/model/ReactionWire.kt.
enum ReactionWire {
    // MARK: - Room

    static let roomTopic = "nostr.reaction"
    /// Read, never sent: edufeed's topic and ours before NIP-29 had one.
    static let edufeedTopic = "edufeed.call"
    static let legacyTopic = "nv.reaction"
    static let legacyMaxBytes = 64
    /// The most a room packet may be: a 1024-character image address and change.
    static let maxRoomBytes = 2048
    static let maxNonce = 32
    static let maxShortcode = 64
    static let maxURL = 1024

    /// One reaction in a room: a Unicode emoji, or a custom one (`custom` set,
    /// `emoji` its `:shortcode:`). `nonce` is nil only from an old `nv.reaction` app.
    struct RoomReaction: Equatable, Sendable {
        let emoji: String
        let nonce: String?
        let custom: CustomEmoji?
    }

    /// A fresh nonce: 12 random letters and digits.
    static func newNonce() -> String {
        let chars = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        return String((0..<12).map { _ in chars.randomElement()! })
    }

    /// The bytes a reaction goes out as on `roomTopic`, or nil for anything
    /// that isn't one emoji or a valid custom emoji, or a bad nonce.
    static func encodeRoom(_ emoji: String, custom: CustomEmoji? = nil, nonce: String) -> Data? {
        guard validNonce(nonce) else { return nil }
        var json: [String: Any] = ["t": "react", "n": nonce]
        if let custom {
            guard validCustom(custom) else { return nil }
            json["e"] = custom.content
            var c: [String: Any] = ["shortcode": custom.shortcode, "url": custom.url]
            if let set = custom.setAddress, validSet(set) { c["set"] = set }
            json["custom"] = c
        } else {
            guard let e = ReactionBurst.oneEmoji(emoji) else { return nil }
            json["e"] = e
        }
        guard let data = try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys, .withoutEscapingSlashes]),
              data.count <= maxRoomBytes else { return nil }
        return data
    }

    /// A received packet's reaction, or nil: another topic (Flotilla and
    /// others use their own), too big, not UTF-8 JSON, `t` not "react", a bad
    /// nonce, not exactly one emoji, or a custom emoji that breaks the rules.
    /// Unknown fields are ignored.
    static func decodeRoom(_ data: Data, topic: String) -> RoomReaction? {
        let legacy = topic == legacyTopic
        guard topic == roomTopic || topic == edufeedTopic || legacy, !data.isEmpty,
              data.count <= (legacy ? legacyMaxBytes : maxRoomBytes),
              String(data: data, encoding: .utf8) != nil,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if legacy {
            // Old NV apps: {"e"} only. Nothing else is trusted there.
            if let t = json["t"], (t as? String) != "react" { return nil }
            guard let e = ReactionBurst.oneEmoji(json["e"] as? String) else { return nil }
            let n = json["n"] as? String
            return RoomReaction(emoji: e, nonce: n.flatMap { validNonce($0) ? $0 : nil }, custom: nil)
        }
        guard json["t"] as? String == "react", let n = json["n"] as? String, validNonce(n),
              let e = json["e"] as? String else { return nil }
        if let raw = json["custom"] {
            guard let c = raw as? [String: Any], let shortcode = c["shortcode"] as? String,
                  let url = c["url"] as? String else { return nil }
            let set = (c["set"] as? String).flatMap { validSet($0) ? $0 : nil }
            let custom = CustomEmoji(shortcode: shortcode, url: url, setAddress: set)
            guard validCustom(custom), e == custom.content else { return nil }
            return RoomReaction(emoji: e, nonce: n, custom: custom)
        }
        guard let one = ReactionBurst.oneEmoji(e) else { return nil }
        return RoomReaction(emoji: one, nonce: n, custom: nil)
    }

    private static func validNonce(_ n: String) -> Bool {
        (1...maxNonce).contains(n.count) && !n.contains(where: { $0.isWhitespace || $0.isNewline })
    }

    /// `^[A-Za-z0-9_-]{1,64}$` and an https address of at most 1024 characters.
    private static func validCustom(_ c: CustomEmoji) -> Bool {
        c.shortcode.count <= maxShortcode
            && c.shortcode.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "-") }
            && !c.shortcode.isEmpty
            && c.url.count <= maxURL && c.url.lowercased().hasPrefix("https://") && CustomEmoji.isValidURL(c.url)
    }

    private static func validSet(_ s: String) -> Bool {
        s.hasPrefix("30030:") && s.count <= 200 && s.split(separator: ":", omittingEmptySubsequences: false).count >= 3
    }

    // MARK: - Stream

    static let streamKind = 7
    /// How far back the reaction filter starts, and how far from now a
    /// reaction's time may be, in seconds.
    static let streamSlack: Int64 = 60
    /// The most the first answer brings back: only the last 10 s ever float.
    static let streamLimit = 50

    /// The stream's reaction filter from `since`.
    static func streamFilter(address: String, since: Int64) -> [String: Any] {
        ["kinds": [streamKind], "#a": [address], "since": since, "limit": streamLimit]
    }

    /// The kind 7's tags for a reaction on `address`.
    static func streamTags(address: String, relay: String, host: String?) -> [[String]] {
        var tags: [[String]] = [["a", address, relay]]
        if let host, !host.isEmpty { tags.append(["p", host]) }
        tags.append(["k", "30311"])
        return tags
    }

    /// A reaction from a relay event's fields, or nil: not kind 7, not for
    /// this stream (its exact `a`), more than 60 s from `now`, older than 10 s
    /// (not yours: it would never float, so the signature isn't even checked),
    /// not exactly one emoji, from someone `hidden` (blocked or muted), or not
    /// signed by who it says (`verify`, called last because it's the costly check).
    static func streamRow(id: String, pubkey: String, kind: Int, createdAt: Int64, content: String,
                          tags: [[String]], address: String, now: Int64, me: String?,
                          hidden: (String) -> Bool, verify: () -> Bool) -> ReactionBurst.Reaction? {
        // Exactly 64 lower-case hex, like nostr-tools on web: the verifier
        // takes upper-case hex, and a second spelling of a key would walk
        // around `hidden` (lower-case sets) and the per-sender cap (Tron, #3312).
        guard kind == streamKind, isHex64(id), isHex64(pubkey),
              tags.contains(where: { $0.count >= 2 && $0[0] == "a" && $0[1] == address }),
              abs(now - createdAt) <= streamSlack else { return nil }
        let mine = me.map { !$0.isEmpty && $0.lowercased() == pubkey } ?? false
        if !mine && Double(now - createdAt) > ReactionBurst.backlog { return nil }
        guard let emoji = ReactionBurst.oneEmoji(content), !hidden(pubkey), verify() else { return nil }
        return ReactionBurst.Reaction(id: id, from: pubkey, emoji: emoji, at: TimeInterval(createdAt), mine: mine)
    }

    private static func isHex64(_ s: String) -> Bool {
        s.utf8.count == 64 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}
