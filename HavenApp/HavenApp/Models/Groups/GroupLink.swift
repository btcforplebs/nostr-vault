import Foundation

/// A group someone handed you: its `GroupRef` and, for a closed group, the
/// invite code that came with it (one-tap join part 1,
/// RESEARCH/NV_ONE_TAP_JOIN_2026_12_04.md). Every way in ends here:
///
/// - `nostrvault://group?ref=<host'id|naddr>[&code=]` (the app link in every invite);
/// - `nostr:naddr1…` of a kind 39000 (what Flotilla and other clients share);
/// - a pasted `host'id`, naddr, link, or a whole multi-line invite message
///   ("Join X in Nostr Vault:", the link, the address, "Invite code: …").
///
/// It only reads; opening one never joins (the preview's Join tap is the
/// consent, because a join publishes). The relay rules are `GroupRef.parse`'s.
/// Pure, so `MediaLogicTests` compiles it. Android twin: ui/navigation/DeepLink.kt
/// `groupLink()` + GroupRef.kt.
struct GroupLink: Equatable {
    let ref: GroupRef
    /// The invite code, trimmed; nil when none came with it.
    let code: String?

    init(ref: GroupRef, code: String? = nil) {
        self.ref = ref
        self.code = Self.cleanCode(code)
    }

    static let scheme = "nostrvault"
    static let host = "group"
    /// Codes longer than this, or with spaces or control characters, are dropped.
    static let maxCodeLength = 128

    // MARK: - Reading

    /// A link the system handed the app. nil for anything that isn't a group:
    /// other `nostrvault://` links, and `nostr:` links to profiles, notes or
    /// addresses of another kind, keep their own routes.
    static func parse(url: URL, allowLoopbackWS: Bool = false) -> GroupLink? {
        parse(urlString: url.absoluteString, allowLoopbackWS: allowLoopbackWS)
    }

    static func parse(urlString raw: String, allowLoopbackWS: Bool = false) -> GroupLink? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = value.lowercased()
        if lower.hasPrefix("nostr:") {
            guard lower.dropFirst(6).hasPrefix("naddr1"),
                  case .success(let ref) = GroupRef.parse(value, allowLoopbackWS: allowLoopbackWS) else { return nil }
            return GroupLink(ref: ref)
        }
        guard lower.hasPrefix(scheme + ":"), let parts = URLComponents(string: value) else { return nil }
        // nostrvault://group?… (host) or nostrvault:///group?… (path).
        let hostPart = parts.host ?? ""
        let token = (hostPart.isEmpty ? parts.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) : hostPart).lowercased()
        guard token == host else { return nil }
        let items = parts.queryItems ?? []
        guard let refText = items.first(where: { $0.name == "ref" })?.value,
              case .success(let ref) = GroupRef.parse(refText, allowLoopbackWS: allowLoopbackWS) else { return nil }
        return GroupLink(ref: ref, code: items.first { $0.name == "code" }?.value)
    }

    /// What was pasted into Join a group. A whole invite message works: the
    /// app link wins, then an naddr, then a `host'id`; a code from the link,
    /// or else from an "Invite code:" line, comes with it.
    static func parse(pasted text: String, allowLoopbackWS: Bool = false) -> Result<GroupLink, GroupRef.ParseError> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = trimmed.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        // One word: GroupRef's own answer, so a typo gets its reason.
        if tokens.count <= 1 {
            if let link = parse(urlString: trimmed, allowLoopbackWS: allowLoopbackWS) { return .success(link) }
            return GroupRef.parse(trimmed, allowLoopbackWS: allowLoopbackWS).map { GroupLink(ref: $0) }
        }
        let lineCode = inviteCodeLine(in: trimmed)
        for token in tokens {
            if let link = parse(urlString: token, allowLoopbackWS: allowLoopbackWS) {
                return .success(GroupLink(ref: link.ref, code: link.code ?? lineCode))
            }
        }
        for token in tokens where token.lowercased().hasPrefix("naddr1") {
            if case .success(let ref) = GroupRef.parse(token, allowLoopbackWS: allowLoopbackWS) {
                return .success(GroupLink(ref: ref, code: lineCode))
            }
        }
        // `host'id` only when the host looks like one ("Bob's group" is words, not a relay).
        for token in tokens where looksLikeHostAndId(token) {
            if case .success(let ref) = GroupRef.parse(token, allowLoopbackWS: allowLoopbackWS) {
                return .success(GroupLink(ref: ref, code: lineCode))
            }
        }
        return .failure(.notAGroup)
    }

    /// The code on an "Invite code: …" line, if there is one.
    static func inviteCodeLine(in text: String) -> String? {
        for line in text.components(separatedBy: .newlines) {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.lowercased().hasPrefix("invite code:") else { continue }
            if let code = cleanCode(String(t.dropFirst("invite code:".count))) { return code }
        }
        return nil
    }

    private static func looksLikeHostAndId(_ token: String) -> Bool {
        let parts = token.split(separator: "'", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        let host = parts[0].replacingOccurrences(of: "wss://", with: "")
        return host.contains(".") || host.contains(":")
    }

    static func cleanCode(_ raw: String?) -> String? {
        guard let code = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !code.isEmpty,
              code.count <= maxCodeLength,
              !code.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) })
        else { return nil }
        return code
    }

    // MARK: - Writing

    /// `nostrvault://group?ref=<host'id>[&code=]`, percent-encoded. The ref
    /// stays `host'id` so every app version that reads invites reads it.
    var appLink: String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let enc = { (s: String) in s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s }
        var link = "\(Self.scheme)://\(Self.host)?ref=\(enc(ref.canonicalId))"
        if let code { link += "&code=\(enc(code))" }
        return link
    }

    /// NIP-19 `naddr` of the group's 39000: its id, its relay, and the relay's
    /// key as the author (the relay signs the 39000). nil without a valid key.
    static func naddr(_ ref: GroupRef, relayKey: String) -> String? {
        let key = relayKey.lowercased()
        guard key.utf8.count == 64, key.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return NostrWebLink.naddr(kind: GroupKinds.metadata, pubkey: key, identifier: ref.groupId, relays: [ref.relayURL])
    }

    /// Share group (every member): the app link, the `nostr:` address other
    /// clients open (when the relay's key is known), and the plain `host'id`.
    static func shareText(name: String, ref: GroupRef, relayKey: String?) -> String {
        var lines = ["Join \(name) in Nostr Vault:", GroupLink(ref: ref).appLink]
        if let relayKey, let naddr = naddr(ref, relayKey: relayKey) { lines.append("nostr:" + naddr) }
        lines.append(ref.canonicalId)
        return lines.joined(separator: "\n")
    }
}
