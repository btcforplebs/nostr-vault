import Foundation

/// Who invited whom among the people a group's relay lets in (NIP-43, pyramid
/// v1.5.1), shown read-only in group info (Logen 12-16,
/// RESEARCH/NV_GANG_PYRAMID_ADJUST_2026_12_15.md §2).
///
/// - The 13534 member list and its 8000/8001 carry no inviter.
/// - pyramid's NIP-86 `listallowedpubkeys` does: one entry per member,
///   reason "invited by root" or "invited by nostr:npub1…, nostr:npub1…".
///   Any signed caller may ask (no root check in v1.5.1). It only reads.
/// - Without that answer (no key to sign, another relay, an error) the
///   list is flat, in the 13534's members.
///
/// Pure, so `MediaLogicTests` compiles it.
enum RelayMemberTree {
    /// One shown row: a member, how deep they sit, and who invited them.
    struct Row: Equatable, Identifiable {
        let pubkey: String
        let depth: Int
        /// Who invited them; empty for the top (root's own picks).
        let invitedBy: [String]
        var id: String { pubkey }
    }

    /// The deepest indent shown; deeper members sit at this level.
    static let maxDepth = 6

    // MARK: - NIP-86 listallowedpubkeys

    /// `{"method":"listallowedpubkeys","params":[]}`.
    static func listBody() -> Data? {
        try? JSONSerialization.data(withJSONObject: ["method": "listallowedpubkeys", "params": [Any]()],
                                    options: [.sortedKeys])
    }

    /// Each member's inviters from the relay's answer; nil when it isn't one
    /// (an error, or a relay that doesn't do the method). An inviter of
    /// "root" means the relay itself, so the member is at the top.
    static func inviters(fromResponse body: Data?) -> [String: [String]]? {
        guard let body, let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              (obj["error"] as? String ?? "").isEmpty,
              let list = obj["result"] as? [[String: Any]] else { return nil }
        var out = [String: [String]]()
        for entry in list {
            guard let key = (entry["pubkey"] as? String)?.lowercased(), GroupWireEvent.isHex64(key) else { continue }
            out[key] = inviters(fromReason: entry["reason"] as? String ?? "")
        }
        return out
    }

    /// "invited by root, nostr:npub1…" → the npubs' hex keys, root left out.
    static func inviters(fromReason reason: String) -> [String] {
        var text = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "invited by "
        guard text.lowercased().hasPrefix(prefix) else { return [] }
        text = String(text.dropFirst(prefix.count))
        var out = [String]()
        for part in text.split(separator: ",") {
            var token = part.trimmingCharacters(in: .whitespaces).lowercased()
            if token.hasPrefix("nostr:") { token = String(token.dropFirst(6)) }
            let hex: String?
            if token.hasPrefix("npub1") {
                hex = Bech32.decode(token)?.hexString
            } else {
                hex = GroupWireEvent.isHex64(token) ? token : nil
            }
            if let hex, !out.contains(hex) { out.append(hex) }
        }
        return out
    }

    // MARK: - Rows

    /// The tree as rows, top first, each member under their first inviter
    /// who is still in. `members` (the 13534) decides who is shown: anyone
    /// in it the answer doesn't name sits at the top, and an inviter who left
    /// lifts their invitees to the top. Siblings in `order` (names, say).
    static func rows(members: Set<String>, inviters: [String: [String]],
                     order: (String, String) -> Bool) -> [Row] {
        var children = [String: [String]]()
        var top = [String]()
        var parentOf = [String: [String]]()
        for member in members {
            let live = (inviters[member] ?? []).filter { $0 != member && members.contains($0) }
            parentOf[member] = live
            if let first = live.first { children[first, default: []].append(member) } else { top.append(member) }
        }
        var out = [Row]()
        var seen = Set<String>()
        func walk(_ key: String, _ depth: Int) {
            guard seen.insert(key).inserted else { return }
            out.append(Row(pubkey: key, depth: min(depth, maxDepth), invitedBy: parentOf[key] ?? []))
            for child in (children[key] ?? []).sorted(by: order) { walk(child, depth + 1) }
        }
        for key in top.sorted(by: order) { walk(key, 0) }
        // A loop (A invited B, B invited A) has no top: shown flat after the rest.
        for key in members.sorted(by: order) where !seen.contains(key) { walk(key, 0) }
        return out
    }

    /// No inviters known: everyone at the top, in `order`.
    static func flatRows(members: Set<String>, order: (String, String) -> Bool) -> [Row] {
        members.sorted(by: order).map { Row(pubkey: $0, depth: 0, invitedBy: []) }
    }
}
