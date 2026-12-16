import Foundation

/// Asks a group's relay who invited whom (`RelayMemberTree`): one NIP-86
/// `listallowedpubkeys`, an HTTP POST signed with a 27235 like
/// `GroupService.addToRelay`'s. It only reads. One answer per relay and
/// account is kept for a minute, so reopening group info doesn't sign again.
@MainActor
enum RelayMemberTreeLoader {
    private static var cache: [String: (at: Date, inviters: [String: [String]])] = [:]
    private static let keep: TimeInterval = 60
    private static let deadline: TimeInterval = 10

    /// Each member's inviters, or nil (no key to sign, the relay refused or
    /// didn't answer): the caller then shows a flat list.
    static func inviters(for ref: GroupRef) async -> [String: [String]]? {
        let groups = GroupService.shared
        guard groups.canSign else { return nil }
        let me = groups.account
        let key = me + "|" + ref.relayURL
        if let hit = cache[key], Date().timeIntervalSince(hit.at) < keep { return hit.inviters }
        guard let url = RelayMembership.managementURL(relayURL: ref.relayURL),
              let body = RelayMemberTree.listBody(),
              let signed = await NostrService.shared.signEventAsync(kind: 27235, content: "", // NIP-98 HTTP auth, never a list
                                                                    tags: RelayMembership.httpAuthTags(url: url, body: body)),
              signed.pubkey == me, ConfigService.shared.activeAccountHexPubkey == me else { return nil }
        let dict: [String: Any] = ["id": signed.id, "pubkey": signed.pubkey, "created_at": signed.created_at,
                                   "kind": signed.kind, "tags": signed.tags, "content": signed.content, "sig": signed.sig]
        guard NostrEventVerifier.isValid(dict), let json = try? JSONSerialization.data(withJSONObject: dict) else { return nil }
        var req = URLRequest(url: url, timeoutInterval: deadline)
        req.httpMethod = "POST"
        req.httpBody = body
        req.setValue(RelayMembership.contentType, forHTTPHeaderField: "Content-Type")
        req.setValue("Nostr " + json.base64EncodedString(), forHTTPHeaderField: "Authorization")
        guard let (data, http) = await CappedBody.fetch(req, seconds: deadline), (200..<300).contains(http.statusCode),
              let inviters = RelayMemberTree.inviters(fromResponse: data),
              groups.account == me else { return nil }
        cache[key] = (Date(), inviters)
        return inviters
    }
}
