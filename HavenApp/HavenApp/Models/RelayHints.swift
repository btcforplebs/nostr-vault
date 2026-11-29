import Foundation

/// Relay hints on the tags of a reply (NIP-10, NIP-22, NIP-65): an `e`/`E`
/// hint names a relay where the note can be found, and a `p`/`P` hint one
/// where the person posts. Both use the person's first public outbox (kind
/// 10002 write relay). The hint used to be the replier's own relay on every
/// `e` and none on `p` (RESEARCH/NV_OUTBOX_MODEL_PLAN_2026_11_29.md §1d), so
/// other clients looked for the note where its author never posted. Twin of
/// ReplyRelayHint.kt.
enum RelayHints {
    /// `pubkey`'s first public `wss://` outbox, or nil.
    static func outboxHint(for pubkey: String, outboxes: [String: [String]]) -> String? {
        for raw in outboxes[pubkey] ?? outboxes[pubkey.lowercased()] ?? [] {
            var url = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            while url.hasSuffix("/") { url.removeLast() }
            guard url.lowercased().hasPrefix("wss://") else { continue }
            let hostPort = String(url.dropFirst("wss://".count))
            if !hostPort.isEmpty, !HavenConfig.isPrivateNetworkHost(hostPort) { return url }
        }
        return nil
    }

    /// `tags` with each event and person hint set from its author's outbox
    /// when one is known:
    /// - `e` with a NIP-10 marker (`["e", id, hint, marker, pubkey]`), and
    ///   NIP-22 `e`/`E` (`["e", id, hint, pubkey]`);
    /// - `p`/`P`: the hint goes in the third slot (added when missing).
    /// Unknown authors keep the hint they had. Other tags are unchanged.
    static func apply(to tags: [[String]], outboxes: [String: [String]]) -> [[String]] {
        tags.map { tag in
            guard tag.count >= 2 else { return tag }
            switch tag[0] {
            case "e", "E":
                guard let author = eventAuthor(tag), let hint = outboxHint(for: author, outboxes: outboxes) else { return tag }
                var out = tag
                out[2] = hint
                return out
            case "p", "P":
                guard let hint = outboxHint(for: tag[1], outboxes: outboxes) else { return tag }
                var out = tag
                if out.count >= 3 { out[2] = hint } else { out.append(hint) }
                return out
            default:
                return tag
            }
        }
    }

    /// The author pubkey an `e`/`E` tag carries: fifth slot after a NIP-10
    /// marker, else the fourth (NIP-22). Needs the hint slot present.
    private static func eventAuthor(_ tag: [String]) -> String? {
        guard tag.count >= 4 else { return nil }
        if tag.count >= 5, isHexKey(tag[4]) { return tag[4] }
        return isHexKey(tag[3]) ? tag[3] : nil
    }

    private static func isHexKey(_ s: String) -> Bool {
        s.count == 64 && s.allSatisfy { $0.isHexDigit }
    }
}
