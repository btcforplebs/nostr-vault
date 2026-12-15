import Foundation

/// NIP-29 "Live audio/video (AV) spaces" (29.md, nips 4a65981): a group whose
/// relay-signed 39000 has a `livekit` tag has a voice room, the relay lists
/// who is in it in a relay-signed 39004, and a member gets a LiveKit token
/// from the group's own relay with a NIP-98 (kind 27235) GET. Group audio G1
/// (RESEARCH/NV_INTEROP_CALLS_2026_12_03.md §3): the model only, no socket,
/// no LiveKit SDK. Matches pyramid (groups/livekit.go) and Nostrord
/// (LiveKitTokenClient.kt). Pure, so `MediaLogicTests` compiles it.
/// Android twin (G4): data/model/groups/GroupVoice.kt.
extension GroupKinds {
    /// The relay's list of who is live in a group's voice room.
    static let livekitParticipants = 39004
}

/// What a group's 39000 says about its voice room.
struct GroupVoiceSupport: Equatable {
    /// The group has a LiveKit room (`livekit` tag).
    let hasRoom: Bool
    /// The group's `supported_kinds`, nil when the tag is absent (every kind).
    let supportedKinds: [Int]?

    /// A present but empty `supported_kinds`: a voice room with no text chat.
    var isVoiceOnly: Bool { supportedKinds?.isEmpty == true }
}

enum GroupVoice {
    /// The NIP-98 HTTP auth kind.
    static let authKind = 27235
    /// pyramid refuses an auth event more than 60 s from its clock.
    static let authWindow: TimeInterval = 60

    // MARK: - Relay events (relay-signed only)

    /// The voice room of `ref`'s group from its 39000. nil unless the
    /// relay's own key signed it and its `d` is the group id: a 39000 from
    /// anyone else could put a fake Join bar on a group.
    static func support(from event: GroupWireEvent, ref: GroupRef,
                        relayKey: GroupRouting.RelayKey) -> GroupVoiceSupport? {
        guard event.kind == GroupKinds.metadata, event.firstTagValue("d") == ref.groupId,
              GroupRouting.verdict(for: event, relayKey: relayKey) == .accept else { return nil }
        let hasRoom = event.tags.contains { $0.first == "livekit" }
        let kinds = event.tags.first { $0.first == "supported_kinds" }
            .map { $0.dropFirst().compactMap { Int($0.trimmingCharacters(in: .whitespaces)) } }
        return GroupVoiceSupport(hasRoom: hasRoom, supportedKinds: kinds)
    }

    /// Who is live in `ref`'s room from its 39004: lowercase 64-hex
    /// pubkeys, each once, in the relay's order. Zero `participant` tags is
    /// an empty room (`[]`). nil unless the relay's own key signed it and
    /// its `d` is the group id.
    static func participants(from event: GroupWireEvent, ref: GroupRef,
                             relayKey: GroupRouting.RelayKey) -> [String]? {
        guard event.kind == GroupKinds.livekitParticipants, event.firstTagValue("d") == ref.groupId,
              GroupRouting.verdict(for: event, relayKey: relayKey) == .accept else { return nil }
        var seen = Set<String>()
        var out: [String] = []
        for tag in event.tags where tag.count >= 2 && tag[0] == "participant" {
            let pubkey = tag[1].lowercased()
            guard GroupWireEvent.isHex64(pubkey), seen.insert(pubkey).inserted else { continue }
            out.append(pubkey)
        }
        return out
    }

    /// The live 39004 of `ref`'s group (it carries `d`, not `h`).
    static func participantsFilter(_ ref: GroupRef) -> [String: Any] {
        ["kinds": [GroupKinds.livekitParticipants], "#d": [ref.groupId]]
    }

    /// The pubkey of a LiveKit participant: the first 64 characters of its
    /// identity (the relay appends a random suffix, so one person can join
    /// twice). nil when they are not 64 hex.
    static func pubkey(fromIdentity identity: String) -> String? {
        let prefix = String(identity.prefix(64)).lowercased()
        return GroupWireEvent.isHex64(prefix) ? prefix : nil
    }

    // MARK: - Token endpoint URLs

    /// `https://<relay host>/.well-known/nip29/livekit`: 204 when the relay
    /// hosts voice rooms. The well-known path is at the host root, whatever
    /// path the relay's websocket uses.
    static func probeURL(_ ref: GroupRef) -> URL? {
        guard let base = httpBase(ref.relayURL) else { return nil }
        return URL(string: base + "/.well-known/nip29/livekit")
    }

    /// `https://<relay host>/.well-known/nip29/livekit/<group-id>`. This
    /// exact string is the auth event's `u`: pyramid compares it byte for byte.
    static func tokenURL(_ ref: GroupRef) -> URL? {
        guard GroupRef.isValidId(ref.groupId), let base = httpBase(ref.relayURL) else { return nil }
        return URL(string: base + "/.well-known/nip29/livekit/" + ref.groupId)
    }

    /// `wss://` → `https://`; `ws://` (debug loopback relay only) → `http://`.
    private static func httpBase(_ relayURL: String) -> String? {
        guard let parts = URLComponents(string: relayURL), let host = parts.host, !host.isEmpty else { return nil }
        let scheme: String
        switch parts.scheme?.lowercased() {
        case "wss": scheme = "https"
        case "ws": scheme = "http"
        default: return nil
        }
        let bare = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        let hostPart = bare.contains(":") ? "[\(bare)]" : bare
        return "\(scheme)://\(hostPart.lowercased())\(parts.port.map { ":\($0)" } ?? "")"
    }

    /// Whether the probe's answer means the relay hosts rooms: a 2xx that
    /// isn't an HTML page (catch-all landing pages answer 200 to every path;
    /// relay29.notoshi.win does).
    static func probeSupportsRooms(status: Int, contentType: String?) -> Bool {
        guard (200...299).contains(status) else { return false }
        return contentType?.lowercased().contains("text/html") != true
    }

    /// What the probe found, for the admins' Voice room switch: rooms, or
    /// why not, so the switch can say so instead of disappearing.
    enum ProbeAnswer: Equatable {
        case rooms
        /// The relay answered, but not with a room-hosting 2xx.
        case noRooms(status: Int)
        /// No answer (offline, DNS, TLS, timeout).
        case unreachable

        /// The line under the switch when it can't be turned on.
        var reason: String? {
            switch self {
            case .rooms: return nil
            case .noRooms(let status) where (200...299).contains(status):
                return "The group's relay doesn't host voice rooms (it answered with a web page)."
            case .noRooms(let status):
                return "The group's relay doesn't host voice rooms (it answered \(status))."
            case .unreachable:
                return "Couldn't reach the group's relay to check for voice rooms."
            }
        }
    }

    /// The probe's answer from its status and content type (nil = no answer).
    static func probeAnswer(status: Int?, contentType: String?) -> ProbeAnswer {
        guard let status else { return .unreachable }
        return probeSupportsRooms(status: status, contentType: contentType) ? .rooms : .noRooms(status: status)
    }

    // MARK: - NIP-98 request

    /// The tags of the kind 27235 auth event for `url`.
    static func authTags(_ url: URL) -> [[String]] {
        [["u", url.absoluteString], ["method", "GET"]]
    }

    /// The `Authorization` header value for a signed auth event's JSON.
    static func authorizationHeader(signedEventJSON: Data) -> String {
        "Nostr " + signedEventJSON.base64EncodedString()
    }

    /// Why a signed auth event must not be sent.
    enum AuthRefusal: Error, Equatable {
        case wrongKind
        /// Signed by a key other than the account's: the mesh key, or
        /// another account. A voice room is joined as the person, never as
        /// a device (the mesh key would also tie the device to the room).
        case wrongSigner
        case wrongURL
        case stale
    }

    /// Checks a signed auth event before it leaves the app: kind 27235,
    /// signed by `account` (the account key or its bunker), `u` = `url`,
    /// `method` GET, and inside pyramid's ±60 s window.
    static func checkAuth(_ event: GroupWireEvent, account: String, url: URL,
                          now: Date = Date()) -> AuthRefusal? {
        guard event.kind == authKind else { return .wrongKind }
        let me = account.lowercased()
        guard GroupWireEvent.isHex64(me), event.pubkey == me else { return .wrongSigner }
        guard event.firstTagValue("u") == url.absoluteString,
              event.firstTagValue("method")?.uppercased() == "GET" else { return .wrongURL }
        guard abs(TimeInterval(event.createdAt) - now.timeIntervalSince1970) <= authWindow else { return .stale }
        return nil
    }

    // MARK: - Token response

    /// What the relay handed out: where the room is and the pass to it.
    struct Credentials: Equatable {
        /// The LiveKit server, `wss://`.
        let serverURL: String
        let token: String
        /// The token's identity (JWT `sub`): the account's pubkey + a suffix.
        let identity: String
        /// false: a listen-only pass (pyramid gives one to a non-member of a
        /// public group). LiveKit's default when the grant omits it is true.
        let canPublish: Bool
    }

    enum TokenError: Error, Equatable {
        /// 403: not allowed in (a private group you aren't in, or the group
        /// has no room). The relay's own words, cleaned for a person.
        case refused(String)
        /// 404: the relay doesn't know the group.
        case noGroup
        /// 401: the relay didn't take the sign-in.
        case authRejected(String)
        /// 200 but not a usable pass: no token, a server that isn't a public
        /// `wss://` (mesh, loopback, plain ws), or a JWT that isn't ours.
        case badResponse
        case server(Int)
    }

    /// Reads the token endpoint's answer. Both field spellings are taken:
    /// pyramid's `server_url`/`participant_token` and `url`/`serverUrl`/`token`
    /// (Nostrord's `parseCredentials`). The JWT's `sub` must start with
    /// `account`: a pass for anyone else is refused, not used.
    static func credentials(status: Int, body: Data, account: String,
                            allowLoopbackWS: Bool = false) -> Result<Credentials, TokenError> {
        switch status {
        case 200...299: break
        case 401: return .failure(.authRejected(reason(body)))
        case 403: return .failure(.refused(reason(body)))
        case 404: return .failure(.noGroup)
        default: return .failure(.server(status))
        }
        guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let token = firstString(obj, ["participant_token", "token"]),
              let rawServer = firstString(obj, ["server_url", "serverUrl", "url"]),
              let server = serverURL(rawServer, allowLoopbackWS: allowLoopbackWS),
              let claims = jwtClaims(token),
              let identity = claims["sub"] as? String,
              let owner = pubkey(fromIdentity: identity), owner == account.lowercased()
        else { return .failure(.badResponse) }
        let canPublish = ((claims["video"] as? [String: Any])?["canPublish"] as? Bool) ?? true
        return .success(Credentials(serverURL: server, token: token, identity: identity, canPublish: canPublish))
    }

    private static func firstString(_ obj: [String: Any], _ keys: [String]) -> String? {
        for key in keys {
            if let value = (obj[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                return value
            }
        }
        return nil
    }

    /// LiveKit takes `wss://` or `https://`; either becomes `wss://` and must
    /// pass the same refusals as a group relay (no mesh, no loopback, no ws).
    static func serverURL(_ raw: String, allowLoopbackWS: Bool = false) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.lowercased().hasPrefix("https://") { value = "wss://" + value.dropFirst("https://".count) }
        guard case .success(let url) = GroupRef.normalizeRelay(value, allowLoopbackWS: allowLoopbackWS) else { return nil }
        return url
    }

    /// The payload of a JWT (`header.payload.signature`, base64url). The
    /// signature is LiveKit's to check; the app only reads `sub` and grants.
    static func jwtClaims(_ token: String) -> [String: Any]? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var b64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /// A refusal body as a person reads it: plain text (pyramid sends
    /// "not allowed to access livekit for this group"), never an HTML page.
    private static func reason(_ body: Data) -> String {
        let text = String(decoding: body.prefix(400), as: UTF8.self)
        if text.lowercased().contains("<html") || text.lowercased().contains("<!doctype") {
            return GroupFrames.reason("")
        }
        return GroupFrames.reason(String(text.prefix(200)))
    }
}
