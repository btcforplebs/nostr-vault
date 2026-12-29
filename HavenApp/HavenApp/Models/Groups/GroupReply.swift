import Foundation

/// A reply in a group chat (NIP-C7, what Flotilla, Chachi and 0xchat read):
/// a kind 9 with `["q", <parent id>, <relay>, <parent pubkey>]`. On receive
/// an `e` tag marked `reply` (older clients) counts too.
/// Android twin: none yet.
enum GroupReply {
    /// The tags a reply to `parentId` by `parentPubkey` adds: the `q`, and a
    /// `p` so its author hears of it (not when it is your own message).
    static func tags(parentId: String, parentPubkey: String, relay: String, me: String) -> [[String]] {
        var tags = [["q", parentId, relay, parentPubkey]]
        if parentPubkey.lowercased() != me.lowercased() { tags.append(["p", parentPubkey]) }
        return tags
    }

    /// The id of the message `tags` reply to, if any: the first `q` with an
    /// event id, else an `e` marked `reply`.
    static func parentId(_ tags: [[String]]) -> String? {
        if let q = tags.first(where: { $0.count >= 2 && $0[0] == "q" && isEventId($0[1]) }) { return q[1].lowercased() }
        if let e = tags.first(where: { $0.count >= 4 && $0[0] == "e" && $0[3] == "reply" && isEventId($0[1]) }) {
            return e[1].lowercased()
        }
        return nil
    }

    /// The parent's first line, short, for the strip on a reply and the bar over the box.
    /// Its own `replyTo` drops a parent's code from its start; `names` are those already known (MessagePreview).
    static func preview(_ text: String, limit: Int = 80, replyTo: String? = nil, names: [String: String] = [:]) -> String {
        let words = MessagePreview.text(text, replyTo: replyTo, names: names)
        let line = words.split(separator: "\n").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        return line.count > limit ? String(line.prefix(limit)) + "…" : line
    }

    /// A `q` value can also be an `naddr` or a `kind:pubkey:d` address; only a 64-hex event id is a chat reply.
    private static func isEventId(_ value: String) -> Bool {
        value.count == 64 && value.allSatisfy(\.isHexDigit)
    }
}
