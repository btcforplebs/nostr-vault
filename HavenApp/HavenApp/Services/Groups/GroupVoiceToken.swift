import Foundation

/// Asks a group's relay for a voice-room pass (NIP-29 Live AV spaces): a
/// GET to `/.well-known/nip29/livekit/<group-id>` with a NIP-98 header
/// signed by the account (key in the app or its bunker, never the mesh
/// key). The rules are `GroupVoice` (G1); this file only does the signing
/// and the HTTP. Android twin (G4): service/groups/GroupVoiceToken.kt.
@MainActor
enum GroupVoiceToken {
    enum Failure: Error, Equatable {
        case cantSign
        case noRoom
        case token(GroupVoice.TokenError)
        case network

        /// What the Join bar says.
        var message: String {
            switch self {
            case .cantSign: return "This account can't sign, so it can't join voice rooms."
            case .noRoom: return "This group has no voice room."
            case .network: return "Couldn't reach the group's relay."
            case .token(let error):
                switch error {
                case .refused(let why): return why
                case .noGroup: return "The relay doesn't know this group."
                case .authRejected(let why): return "The relay didn't take the sign-in. \(why)"
                case .badResponse: return "The relay's voice room answer wasn't usable."
                case .server(let code): return "The relay answered \(code)."
                }
            }
        }
    }

    /// Whether `ref`'s relay hosts voice rooms (204 at the probe URL), cached
    /// per host for the app's run. Unreachable is "no" and not cached.
    static func relaySupportsRooms(_ ref: GroupRef) async -> Bool {
        guard let url = GroupVoice.probeURL(ref) else { return false }
        let key = url.absoluteString
        if let known = probeCache[key] { return known }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.httpMethod = "GET"
        guard let (_, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse else { return false }
        let yes = GroupVoice.probeSupportsRooms(status: http.statusCode,
                                                contentType: http.value(forHTTPHeaderField: "Content-Type"))
        probeCache[key] = yes
        return yes
    }

    private static var probeCache: [String: Bool] = [:]

    /// Signs the NIP-98 event as `account` and fetches the pass.
    static func fetch(_ ref: GroupRef, account: String) async -> Result<GroupVoice.Credentials, Failure> {
        guard let url = GroupVoice.tokenURL(ref) else { return .failure(.noRoom) }
        guard !account.isEmpty, !FeedService.activeAccountIsReadOnly,
              let signed = await NostrService.shared.signEventAsync(kind: 27235, content: "",
                                                                    tags: GroupVoice.authTags(url)),
              ConfigService.shared.activeAccountHexPubkey == account
        else { return .failure(.cantSign) }
        let wire = GroupWireEvent(id: signed.id, pubkey: signed.pubkey, createdAt: Int(signed.created_at),
                                  kind: signed.kind, tags: signed.tags, content: signed.content)
        let dict: [String: Any] = ["id": signed.id, "pubkey": signed.pubkey, "created_at": signed.created_at,
                                   "kind": signed.kind, "tags": signed.tags, "content": signed.content, "sig": signed.sig]
        guard GroupVoice.checkAuth(wire, account: account, url: url) == nil,
              NostrEventVerifier.isValid(dict),
              let json = try? JSONSerialization.data(withJSONObject: dict)
        else { return .failure(.cantSign) }

        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = "GET"
        req.setValue(GroupVoice.authorizationHeader(signedEventJSON: json), forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (body, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse else { return .failure(.network) }
        return GroupVoice.credentials(status: http.statusCode, body: body, account: account)
            .mapError { .token($0) }
    }
}
