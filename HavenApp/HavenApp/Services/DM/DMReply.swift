import Foundation

/// A DM reply, the plain NIP-17 way: the kind 14 (or 15) rumor carries
/// `["e", <parent rumor id>, <relay hint>]` naming the message it answers.
/// One-to-one and multi-person DMs alike. Read back from any client's
/// rumor, so replies sent elsewhere show their quote here too.
/// Android and web should send and read the same shape.
enum DMReply {
    /// The tag a reply adds to its rumor. The relay hint stays empty: the
    /// parent is a sealed rumor that lives on no relay by its own id.
    static func tags(parent rumorId: String?) -> [[String]] {
        guard let rumorId, isEventId(rumorId) else { return [] }
        return [["e", rumorId, ""]]
    }

    /// The parent a received rumor answers: an `e` tag marked "reply" if
    /// there is one (NIP-10 style clients), else the first `e` with no
    /// marker. One marked "root", "mention" or anything else is never the
    /// parent. Only for chat messages (kind 14 / 15); a reaction's `e` is its
    /// target. Same rule as Android (agreed with Tara, 2026-12-08).
    static func parent(in rumorTags: [[String]], kind: Int) -> String? {
        guard kind == 14 || kind == 15 else { return nil }
        let es = rumorTags.filter { $0.count >= 2 && $0[0] == "e" && isEventId($0[1]) }
        let marked = es.first { $0.count >= 4 && $0[3] == "reply" }
        let unmarked = es.first { $0.count < 4 || $0[3].isEmpty }
        return (marked ?? unmarked)?[1].lowercased()
    }

    /// The parent's first line, for the quote and the reply bar.
    static func preview(_ content: String, replyTo: String? = nil, names: [String: String] = [:]) -> String {
        GroupReply.preview(content, replyTo: replyTo, names: names)
    }

    private static func isEventId(_ s: String) -> Bool {
        s.count == 64 && s.allSatisfy(\.isHexDigit)
    }
}
