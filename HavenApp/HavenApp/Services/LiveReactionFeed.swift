import Foundation

/// A livestream's emoji reactions on the wire (plan §5b): public kind 7 on the
/// stream's address, read with a filter of its own on the chat's sockets so a
/// burst of hearts can never push chat lines out of the chat's limit. The
/// accept rules are `ReactionWire.streamRow`; LiveChatService opens the
/// subscription and sends. Web: readers/live-reactions.js.
enum LiveReactionFeed {
    /// The REQ for `address` from `since`.
    static func request(subId: String, address: String, since: Int64) -> String? {
        let req = ["REQ", subId, ReactionWire.streamFilter(address: address, since: since)] as [Any]
        guard let data = try? JSONSerialization.data(withJSONObject: req) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// A reaction from a relay message, or nil. Runs off the main thread: the
    /// signature is checked last, and only for a reaction that could still float.
    nonisolated static func row(message: String, address: String, me: String?,
                                blocked: Set<String>, now: Int64) -> ReactionBurst.Reaction? {
        guard let data = message.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [Any],
              json.count >= 3, let event = json[2] as? [String: Any],
              let kind = event["kind"] as? Int, kind == ReactionWire.streamKind,
              let id = event["id"] as? String,
              let pubkey = event["pubkey"] as? String,
              let createdAt = event["created_at"] as? Int64,
              let tags = event["tags"] as? [[String]],
              let content = event["content"] as? String
        else { return nil }
        return ReactionWire.streamRow(id: id, pubkey: pubkey, kind: kind, createdAt: createdAt, content: content,
                                      tags: tags, address: address, now: now, me: me,
                                      hidden: { blocked.contains($0) },
                                      verify: { NostrEventVerifier.isValid(event) })
    }
}
