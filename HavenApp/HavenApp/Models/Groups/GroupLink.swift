import Foundation

/// A group someone handed you: its `GroupRef` and, for a closed group, the
/// invite code that came with it (one-tap join part 1,
/// RESEARCH/NV_ONE_TAP_JOIN_2026_12_04.md). Every way in ends here:
///
/// - `https://nostrvault.app/g/<naddr|host'id>[?code=]` (the shared page; pasted only,
///   since there are no verified app links yet);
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
    /// A relay invite code (NIP-43 28935 `claim`, param `rc`, frozen): the
    /// Join tap claims it first so the newcomer can post
    /// (`RelayMembership`, RESEARCH/NV_RELAY_INVITE_FLOW_2026_12_15.md).
    let relayCode: String?

    init(ref: GroupRef, code: String? = nil, relayCode: String? = nil) {
        self.ref = ref
        self.code = Self.cleanCode(code)
        self.relayCode = Self.cleanCode(relayCode)
    }

    /// The link param of `relayCode`. Frozen: web and Android read it too.
    static let relayCodeParam = "rc"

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
        // https://<any host>/g/<token>[?code=]: the shared page (a copy on another domain reads the same).
        if lower.hasPrefix("https://") || lower.hasPrefix("http://") {
            guard let parts = URLComponents(string: value) else { return nil }
            let segments = parts.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: true)
            guard segments.count == 2, segments[0] == "g",
                  let tokenText = String(segments[1]).removingPercentEncoding,
                  case .success(let ref) = GroupRef.parse(tokenText, allowLoopbackWS: allowLoopbackWS) else { return nil }
            return GroupLink(ref: ref, code: parts.queryItems?.first { $0.name == "code" }?.value,
                             relayCode: parts.queryItems?.first { $0.name == relayCodeParam }?.value)
        }
        guard lower.hasPrefix(scheme + ":"), let parts = URLComponents(string: value) else { return nil }
        // nostrvault://group?… (host) or nostrvault:///group?… (path).
        let hostPart = parts.host ?? ""
        let token = (hostPart.isEmpty ? parts.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) : hostPart).lowercased()
        guard token == host else { return nil }
        let items = parts.queryItems ?? []
        guard let refText = items.first(where: { $0.name == "ref" })?.value,
              case .success(let ref) = GroupRef.parse(refText, allowLoopbackWS: allowLoopbackWS) else { return nil }
        return GroupLink(ref: ref, code: items.first { $0.name == "code" }?.value,
                         relayCode: items.first { $0.name == relayCodeParam }?.value)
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
                return .success(GroupLink(ref: link.ref, code: link.code ?? lineCode, relayCode: link.relayCode))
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

    /// The code field after the pasted address changed. A code the last link
    /// filled in goes with that link; one typed by hand stays.
    /// `filled` is what a link put there, nil when nothing did.
    static func codeField(current: String, filled: String?, linkCode: String?) -> (code: String, filled: String?) {
        let typed = current.trimmingCharacters(in: .whitespaces)
        guard typed.isEmpty || typed == filled else { return (current, nil) }
        return (linkCode ?? "", linkCode)
    }

    // MARK: - Writing
    //
    // The same format as web (net/group-link.js) and Android, agreed 12-04:
    // - the link: https://nostrvault.app/g/<token>[?code=][&rc=]
    // - the app link: nostrvault://group?ref=<token>[&code=][&rc=]
    //   (`rc` added 12-15, the relay invite: RelayMembership)
    // - token: the 39000's naddr (relay's NIP-11 key as author) when the key is
    //   known, else `host'id` (most clients refuse an naddr with no author).
    // - the share text: "Join <name> in Nostr Vault:", the link, the app link,
    //   `host'id`, and "Invite code: <code>" only with a code.

    static let site = "https://nostrvault.app"

    private static func enc(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    private static func token(_ ref: GroupRef, relayKey: String?) -> String {
        relayKey.flatMap { naddr(ref, relayKey: $0) } ?? ref.canonicalId
    }

    /// `code=…&rc=…`, each only when present.
    private var codeQuery: String? {
        let parts = [code.map { "code=\(Self.enc($0))" }, relayCode.map { "\(Self.relayCodeParam)=\(Self.enc($0))" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: "&")
    }

    /// `nostrvault://group?ref=<host'id>[&code=]`: no relay key at hand.
    var appLink: String { appLink(relayKey: nil) }

    /// `nostrvault://group?ref=<naddr | host'id>[&code=]`.
    func appLink(relayKey: String?) -> String {
        "\(Self.scheme)://\(Self.host)?ref=\(Self.enc(Self.token(ref, relayKey: relayKey)))" + (codeQuery.map { "&" + $0 } ?? "")
    }

    /// `https://nostrvault.app/g/<naddr | host'id>[?code=]`: the page anyone can open.
    func webLink(relayKey: String?) -> String {
        "\(Self.site)/g/\(Self.enc(Self.token(ref, relayKey: relayKey)))" + (codeQuery.map { "?" + $0 } ?? "")
    }

    /// NIP-19 `naddr` of the group's 39000: its id, its relay, and the relay's
    /// key as the author (the relay signs the 39000). nil without a valid key.
    static func naddr(_ ref: GroupRef, relayKey: String) -> String? {
        let key = relayKey.lowercased()
        guard key.utf8.count == 64, key.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return NostrWebLink.naddr(kind: GroupKinds.metadata, pubkey: key, identifier: ref.groupId, relays: [ref.relayURL])
    }

    /// Share group (any member, no code), Share invite (an admin, with the
    /// code) and Invite a friend (a relay member, with `relayCode`).
    static func shareText(name: String, ref: GroupRef, relayKey: String?, code: String? = nil,
                          relayCode: String? = nil) -> String {
        let link = GroupLink(ref: ref, code: code, relayCode: relayCode)
        var lines = ["Join \(name) in Nostr Vault:", link.webLink(relayKey: relayKey),
                     link.appLink(relayKey: relayKey), ref.canonicalId]
        if let code = link.code { lines.append("Invite code: \(code)") }
        return lines.joined(separator: "\n")
    }
}

/// One tap on Join: the relay invite first, when the link has one, then the
/// group. Closing the screen cancels it, so a claim that is answered after
/// that never goes on to join.
@MainActor
final class GroupJoinAttempt {
    enum Outcome<Answer> {
        case cancelled
        /// The relay turned the invite down (its reason); the group wasn't asked.
        case inviteRefused(String)
        case answered(Answer)
    }

    private(set) var isCancelled = false

    func cancel() { isCancelled = true }

    /// `claim` returns nil when the relay took the invite, else why not.
    func run<Answer>(claim: (() async -> String?)?, join: () async -> Answer) async -> Outcome<Answer> {
        if let claim {
            let refused = await claim()
            if isCancelled { return .cancelled }
            if let refused { return .inviteRefused(refused) }
        }
        guard !isCancelled else { return .cancelled }
        return .answered(await join())
    }
}
