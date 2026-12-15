import Foundation

/// The two ways a reaction travels (voice room plan §5/§5b):
/// - **Room** (private): ONE reliable LiveKit data message on topic
///   `nostr.reaction`, `{"t":"react","e":"🔥"}` plus `custom`
///   `{shortcode, url, set?}` for a NIP-30 emoji (then `e` is `:shortcode:`),
///   at most 4096 bytes, per NIP-29 "Reactions in AV spaces" as staab shaped
///   it (https://github.com/nostr-protocol/nips/pull/2583): no nonce, no
///   dedupe; a packet with no participant identity is dropped; the sender is
///   the first 64 characters of the identity. Nothing is stored. Not a text
///   stream: any participant could hold every receiver on an endless one
///   (staab). The old `nv.reaction` / `edufeed.call` topics are gone
///   (Logen d919bfdb).
/// - **Stream** (public): kind 7, content = the emoji, tags
///   `["a", <30311 address>, <relay>]`, `["p", <host>]`, `["k", "30311"]`, read
///   with its own filter `{kinds:[7], "#a":[address], since: now-60, limit: 50}`,
///   never mixed into the chat's REQ. Plain signed, no proof of work.
/// Web: net/voice-reactions.js + readers/live-reactions.js. Android twin:
/// data/model/ReactionWire.kt.
enum ReactionWire {
    // MARK: - Room

    /// The data message topic (NIP-29).
    static let roomTopic = "nostr.reaction"
    /// The most a room reaction packet may be.
    static let maxRoomBytes = 4096
    static let maxShortcode = 64
    static let maxURL = 1024

    /// One reaction in a room: a Unicode emoji, or a custom one (`custom` set,
    /// `emoji` its `:shortcode:`).
    struct RoomReaction: Equatable, Sendable {
        let emoji: String
        let custom: CustomEmoji?
    }

    /// The bytes a reaction goes out as on `roomTopic`, or nil for anything
    /// that isn't one emoji or a valid custom emoji.
    static func encodeRoom(_ emoji: String, custom: CustomEmoji? = nil) -> Data? {
        var json: [String: Any] = ["t": "react"]
        if let custom {
            guard validCustom(custom) else { return nil }
            json["e"] = custom.content
            var c: [String: Any] = ["shortcode": custom.shortcode, "url": custom.url]
            if let set = custom.setAddress, validSet(set) { c["set"] = set }
            json["custom"] = c
        } else {
            guard let e = roomEmoji(emoji) else { return nil }
            json["e"] = e
        }
        guard let data = try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys, .withoutEscapingSlashes]),
              data.count <= maxRoomBytes else { return nil }
        return data
    }

    /// A received packet's reaction, or nil: another topic, over 4096 bytes,
    /// not UTF-8 JSON, `t` not "react", not exactly one allowed emoji, or a
    /// custom emoji that breaks the rules. Unknown fields are ignored.
    static func decodeRoom(_ data: Data, topic: String) -> RoomReaction? {
        guard topic == roomTopic, !data.isEmpty, data.count <= maxRoomBytes,
              String(data: data, encoding: .utf8) != nil,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return reaction(json)
    }

    private static func reaction(_ json: [String: Any]) -> RoomReaction? {
        guard json["t"] as? String == "react", let e = json["e"] as? String else { return nil }
        if let raw = json["custom"] {
            guard let c = raw as? [String: Any], let shortcode = c["shortcode"] as? String,
                  let url = c["url"] as? String else { return nil }
            let set = (c["set"] as? String).flatMap { validSet($0) ? $0 : nil }
            let custom = CustomEmoji(shortcode: shortcode, url: url, setAddress: set)
            guard validCustom(custom), e == custom.content else { return nil }
            return RoomReaction(emoji: e, custom: custom)
        }
        guard let one = roomEmoji(e) else { return nil }
        return RoomReaction(emoji: one, custom: nil)
    }

    /// NIP-29's emoji rule: one character of at most 32 UTF-16 code units,
    /// every code point Emoji or Emoji_Component, or ZWJ / VS16. So ❤️,
    /// keycaps, ZWJ families and subdivision flags pass; letters, spaces
    /// and markup don't. (Like the NIP, "1" and "#" alone pass too.)
    static func roomEmoji(_ raw: String?) -> String? {
        guard let s = raw, !s.isEmpty, s.utf16.count <= 32, s.count == 1,
              s.unicodeScalars.allSatisfy(allowedScalar) else { return nil }
        return s
    }

    /// Emoji, Emoji_Component (Swift has no property for it: # * 0-9, ZWJ,
    /// U+20E3 keycap, VS16, regional indicators, skin tones, hair, tags), ZWJ, VS16.
    private static func allowedScalar(_ u: Unicode.Scalar) -> Bool {
        if u.properties.isEmoji { return true }
        switch u.value {
        case 0x23, 0x2A, 0x30...0x39, 0x200D, 0x20E3, 0xFE0F,
             0x1F1E6...0x1F1FF, 0x1F3FB...0x1F3FF, 0x1F9B0...0x1F9B3, 0xE0020...0xE007F:
            return true
        default:
            return false
        }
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
