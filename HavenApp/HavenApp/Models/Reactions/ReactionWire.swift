import Foundation

/// The two ways a reaction travels (voice room plan §5/§5b), the contract
/// written once in web `net/reaction-burst.js` (#3302):
/// - **Room** (private): a LiveKit data message, reliable, topic
///   `nv.reaction`, payload JSON `{"e":"<emoji>"}`, at most 64 bytes. Nothing
///   is stored. The sender is the packet's LiveKit identity.
/// - **Stream** (public): kind 7, content = the emoji, tags
///   `["a", <30311 address>, <relay>]`, `["p", <host>]`, `["k", "30311"]`, read
///   with its own filter `{kinds:[7], "#a":[address], since: now-60, limit: 50}`,
///   never mixed into the chat's REQ. Plain signed, no proof of work.
/// Web: net/voice-reactions.js + readers/live-reactions.js. Android twin:
/// data/model/ReactionWire.kt.
enum ReactionWire {
    // MARK: - Room

    static let roomTopic = "nv.reaction"
    static let maxRoomBytes = 64

    /// The bytes a reaction goes out as, or nil for anything that isn't one emoji.
    static func encodeRoom(_ emoji: String) -> Data? {
        guard let e = ReactionBurst.oneEmoji(emoji),
              let data = try? JSONSerialization.data(withJSONObject: ["e": e]),
              data.count <= maxRoomBytes else { return nil }
        return data
    }

    /// A received packet's emoji, or nil: another topic (Flotilla and others
    /// ignore ours, and we theirs), over 64 bytes, not UTF-8 JSON, or not
    /// exactly one emoji.
    static func decodeRoom(_ data: Data, topic: String) -> String? {
        guard topic == roomTopic, !data.isEmpty, data.count <= maxRoomBytes,
              String(data: data, encoding: .utf8) != nil,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return ReactionBurst.oneEmoji(json["e"] as? String)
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
