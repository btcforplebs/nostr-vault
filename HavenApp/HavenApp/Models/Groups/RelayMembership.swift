import Foundation
import CryptoKit

/// Who is in a group's relay, and its invites (NIP-43, pyramid v1.5.1;
/// RESEARCH/NV_RELAY_INVITE_FLOW_2026_12_15.md §1). A group member can be
/// in the group (its 39002) and still not in the relay: on pyramid they
/// can't post until a relay member lets them in. The UI never says
/// "relay" (Logen): it says "Not fully joined", "Join Group" and
/// "Invite a friend".
///
/// - 13534: the relay's member list, signed by the relay's own key (NIP-11
///   `self`); 8000 / 8001 add or remove one member live.
/// - 28935: a fresh invite code, minted by the relay for each REQ (so one
///   REQ per tap, never on render), signed by the relay's key.
/// - 28934: a newcomer's claim of a code. "duplicate:" means already in.
/// - NIP-86 `allowpubkey`: any relay member with invites left adds one
///   pubkey directly (an HTTP POST signed with a 27235).
///
/// Pure, so `MediaLogicTests` compiles it. Android twin:
/// data/model/groups/RelayMembership.kt; web: net/relay-membership.js.
enum RelayMembership {
    static let membersKind = 13534
    static let addedKind = 8000
    static let removedKind = 8001
    static let inviteKind = 28935
    static let claimKind = 28934
    static let httpAuthKind = 27235

    // MARK: - NIP-11

    /// What a relay's NIP-11 says about invites.
    struct Support: Equatable {
        /// Lists NIP 43 (relay membership).
        let invites: Bool
        /// The relay's own key (`self`): only it signs 13534, 8000/8001 and 28935.
        let relayKey: String?

        static let none = Support(invites: false, relayKey: nil)
    }

    static func support(fromInfo data: Data?) -> Support {
        guard let data, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .none }
        let nips = (obj["supported_nips"] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.intValue }
        let key = (obj["self"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return Support(invites: nips.contains(43), relayKey: key.flatMap { GroupWireEvent.isHex64($0) ? $0 : nil })
    }

    // MARK: - Members

    /// The relay's member list from its 13534; nil when it isn't one, or
    /// another key signed it (anyone can publish a 13534 that lists anyone).
    static func members(from event: GroupWireEvent, relayKey: String) -> Set<String>? {
        guard event.kind == membersKind, event.pubkey == relayKey.lowercased() else { return nil }
        var out = Set<String>()
        for tag in event.tags where tag.count >= 2 && tag[0] == "member" {
            let key = tag[1].lowercased()
            if GroupWireEvent.isHex64(key) { out.insert(key) }
        }
        return out
    }

    /// `current` after a relay-signed 8000 (added) or 8001 (removed); nil
    /// when `event` is neither or isn't the relay's.
    static func applying(_ event: GroupWireEvent, to current: Set<String>, relayKey: String) -> Set<String>? {
        guard event.pubkey == relayKey.lowercased(),
              event.kind == addedKind || event.kind == removedKind else { return nil }
        var next = current
        for tag in event.tags where tag.count >= 2 && tag[0] == "p" {
            let key = tag[1].lowercased()
            guard GroupWireEvent.isHex64(key) else { continue }
            if event.kind == addedKind { next.insert(key) } else { next.remove(key) }
        }
        return next
    }

    /// Group members (39002) the relay doesn't list yet, in the group's order.
    static func notFullyJoined(groupMembers: [String], relayMembers: Set<String>) -> [String] {
        var seen = Set<String>()
        return groupMembers.map { $0.lowercased() }.filter { !relayMembers.contains($0) && seen.insert($0).inserted }
    }

    /// The REQ filters that read the member list and its live changes.
    static func membersFilters(since: Int) -> [[String: Any]] {
        [["kinds": [membersKind], "limit": 1], ["kinds": [addedKind, removedKind], "since": since]]
    }

    // MARK: - Invite codes (28935)

    struct Invite: Equatable {
        let code: String
        /// Unix seconds; nil when the relay set none.
        let expiresAt: Int?
    }

    /// The code in a relay-minted 28935 for `account`; nil if another key
    /// signed it, it names someone else, or its code is missing or expired.
    static func invite(from event: GroupWireEvent, relayKey: String, account: String,
                       now: Date = Date()) -> Invite? {
        guard event.kind == inviteKind, event.pubkey == relayKey.lowercased(),
              let code = event.firstTagValue("claim"), isCode(code) else { return nil }
        if let p = event.firstTagValue("p"), p.lowercased() != account.lowercased() { return nil }
        let expiresAt = event.firstTagValue("expiration").flatMap(Int.init)
        if let expiresAt, TimeInterval(expiresAt) <= now.timeIntervalSince1970 { return nil }
        return Invite(code: code, expiresAt: expiresAt)
    }

    static func inviteFilter() -> [String: Any] { ["kinds": [inviteKind]] }

    enum MintFailure: Error, Equatable {
        /// The relay said this member's invites are used up.
        case usedAll
        /// Not a member of the relay: no invites to give.
        case notMember
        case other(String)

        var message: String {
            switch self {
            case .usedAll: return "You've used all your invites."
            case .notMember: return "You can't invite people to this group yet."
            case .other(let why): return why
            }
        }
    }

    /// What a CLOSED for the mint REQ means.
    static func mintFailure(_ closed: String) -> MintFailure {
        let lower = closed.lowercased()
        if lower.contains("exhausted") || lower.contains("quota") { return .usedAll }
        if lower.contains("only members") { return .notMember }
        return .other(GroupFrames.reason(closed))
    }

    // MARK: - Claim (28934)

    /// A claim of `code`. Always with `claim`: a 28934 without one is an
    /// access request on pyramid, which this app never sends.
    static func claimTags(_ code: String) -> [[String]] { [["claim", code], ["-"]] }

    enum ClaimResult: Equatable {
        case joined
        case failed(String)
    }

    /// The relay's OK to a claim. "duplicate:" is success: already in.
    static func claimResult(accepted: Bool, message: String) -> ClaimResult {
        let lower = message.lowercased()
        if accepted || lower.hasPrefix("duplicate:") { return .joined }
        if lower.contains("expired") { return .failed("This invite has expired.") }
        if lower.contains("invalid invite code") { return .failed("This invite was already used or doesn't work.") }
        if lower.contains("quota") { return .failed("The person who invited you has no invites left.") }
        return .failed(GroupFrames.reason(message))
    }

    /// pyramid's codes: 32 hex. Others may differ, so any short token without spaces.
    static func isCode(_ code: String) -> Bool { GroupLink.cleanCode(code) == code }

    // MARK: - Adding a member directly (NIP-86)

    /// The relay's HTTP address for NIP-86: `wss://` → `https://`, `ws://`
    /// (the local test relay) → `http://`, same host and path.
    static func managementURL(relayURL: String) -> URL? {
        guard var parts = URLComponents(string: relayURL), let host = parts.host, !host.isEmpty else { return nil }
        switch parts.scheme?.lowercased() {
        case "wss": parts.scheme = "https"
        case "ws": parts.scheme = "http"
        default: return nil
        }
        if parts.path.isEmpty { parts.path = "/" }
        return parts.url
    }

    /// The JSON-RPC body: `{"method":"allowpubkey","params":["<hex>","<reason>"]}`.
    static func allowBody(pubkey: String, reason: String) -> Data? {
        let obj: [String: Any] = ["method": "allowpubkey", "params": [pubkey.lowercased(), reason]]
        return try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    static func payloadHash(_ body: Data) -> String {
        SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
    }

    /// The 27235's tags for a POST of `body` to `url` (khatru checks all three).
    static func httpAuthTags(url: URL, body: Data) -> [[String]] {
        [["u", url.absoluteString], ["method", "POST"], ["payload", payloadHash(body)]]
    }

    static let contentType = "application/nostr+json+rpc"

    enum AddResult: Equatable {
        case added
        case failed(String)
    }

    /// The relay's JSON-RPC answer. "already invited" is success (they're in).
    static func addResult(status: Int, body: Data?) -> AddResult {
        let obj = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let error = (obj?["error"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if error.isEmpty, (200..<300).contains(status), obj != nil { return .added }
        let lower = error.lowercased()
        if lower.contains("already invited") { return .added }
        if lower.hasPrefix("cannot invite more than") { return .failed(MintFailure.usedAll.message) }
        if lower.contains("isn't an active member") || lower.contains("not authenticated") {
            return .failed("You can't add people to this group yet.")
        }
        if error.isEmpty { return .failed("Couldn't reach the group (\(status)).") }
        return .failed(error.prefix(1).uppercased() + error.dropFirst())
    }
}
