import Foundation
import CryptoKit

// NIP-AC (nips #2301) call signaling: kinds 25050-25055, each signed by the
// account and sent inside an ephemeral kind 21059 gift wrap (CallGiftWrap).
// Pure Foundation, so MediaLogicTests compiles this same file.
// Android twin: service/calls/NipAcEvent.kt. Web twin: src/net/calls/nipac.js.

enum NIPACKind: Int, CaseIterable {
    case offer = 25050
    case answer = 25051
    case iceCandidate = 25052
    case hangup = 25053
    case reject = 25054
    case renegotiate = 25055

    /// NIP-31 `alt` text, as in the NIP's examples.
    var alt: String {
        switch self {
        case .offer: return "WebRTC call offer"
        case .answer: return "WebRTC call answer"
        case .iceCandidate: return "WebRTC ICE candidate"
        case .hangup: return "WebRTC call hangup"
        case .reject: return "WebRTC call rejection"
        case .renegotiate: return "WebRTC call renegotiation"
        }
    }
}

enum CallMediaType: String, Equatable {
    case voice
    case video
}

/// The ephemeral gift wrap kind every NIP-AC event travels in.
enum NIPACWrap {
    static let kind = 21059
}

/// One signaling event, before signing: what `CallStateMachine` asks
/// `CallSignaling` to send. `recipients` are the inner `p` tags; `wrapTo` are
/// the pubkeys a wrap is made for (the peer, and for answer/reject also
/// yourself so your other devices stop ringing).
struct NIPACOutgoing: Equatable {
    let kind: NIPACKind
    let callId: String
    let content: String
    let recipients: [String]
    let wrapTo: [String]
    var callType: CallMediaType? = nil
    var extraTags: [[String]] = []

    /// The inner event's tags: `p` per recipient, `call-id`, `call-type`
    /// (offers only), `alt`, then any extra (the `fips` tag).
    var tags: [[String]] {
        var tags = recipients.map { ["p", $0] }
        tags.append(["call-id", callId])
        if kind == .offer, let callType { tags.append(["call-type", callType.rawValue]) }
        tags.append(["alt", kind.alt])
        tags.append(contentsOf: extraTags)
        return tags
    }
}

/// A NIP-AC event that was unwrapped and whose signature checked out.
struct NIPACEvent: Equatable {
    let id: String
    let kind: NIPACKind
    let sender: String
    let createdAt: Int64
    let callId: String
    let recipients: [String]
    let content: String
    let callType: CallMediaType?
    let fips: NIPACFipsTag?

    /// Reads a verified inner event. Nil for any other kind, or one missing a
    /// `call-id` or `p` tag, or an offer without a valid `call-type`.
    init?(id: String, pubkey: String, createdAt: Int64, kind: Int, tags: [[String]], content: String) {
        guard let kind = NIPACKind(rawValue: kind) else { return nil }
        let recipients = tags.filter { $0.count >= 2 && $0[0] == "p" }.map { $0[1].lowercased() }
        guard !recipients.isEmpty,
              let callId = tags.first(where: { $0.count >= 2 && $0[0] == "call-id" })?[1],
              !callId.isEmpty, callId.count <= 128 else { return nil }
        let callType = tags.first(where: { $0.count >= 2 && $0[0] == "call-type" }).flatMap { CallMediaType(rawValue: $0[1]) }
        if kind == .offer && callType == nil { return nil }
        self.id = id
        self.kind = kind
        self.sender = pubkey.lowercased()
        self.createdAt = createdAt
        self.callId = callId
        self.recipients = recipients
        self.content = content
        self.callType = kind == .offer ? callType : nil
        self.fips = NIPACFipsTag(tags: tags)
    }

    /// More than one recipient: a group call. Not supported in v1; the state
    /// machine ignores those offers.
    var isGroupCall: Bool {
        Set(recipients).subtracting([sender]).count > 1
    }
}

/// The extra tag NV puts on offers and answers so the two FIPS engines can
/// punch between device keys: `["fips", "<device npub>", "<device sig>"]`.
/// Other NIP-AC clients ignore it.
///
/// The signature is the device key's Schnorr signature over the id of the
/// proof event (`proofEvent`): kind 21242, `created_at` 0, tags
/// `[["call-id", <call-id>], ["p", <account hex>]]`, content "". So the
/// device agreed to this one call for this one account, and every platform
/// signs and checks it with the NIP-01 tools it already has (Android twin:
/// NipAcEvent.kt; web: nipac.js). Without it a caller could name someone
/// else's device and point our engine at it.
struct NIPACFipsTag: Equatable {
    static let proofKind = 21242

    let deviceNpub: String
    let signature: String

    init(deviceNpub: String, signature: String) {
        self.deviceNpub = deviceNpub
        self.signature = signature
    }

    init?(tags: [[String]]) {
        guard let tag = tags.first(where: { $0.count >= 3 && $0[0] == "fips" }),
              tag[1].hasPrefix("npub1"), tag[2].count == 128 else { return nil }
        self.deviceNpub = tag[1]
        self.signature = tag[2].lowercased()
    }

    var tag: [String] { ["fips", deviceNpub, signature] }

    /// The proof event's unsigned fields for `deviceHex`.
    static func proofTags(callId: String, accountPubkey: String) -> [[String]] {
        [["call-id", callId], ["p", accountPubkey.lowercased()]]
    }

    /// NIP-01 id of the proof event: what the device signs.
    static func proofId(deviceHex: String, callId: String, accountPubkey: String) -> String? {
        let array: [Any] = [0, deviceHex.lowercased(), 0, proofKind,
                            proofTags(callId: callId, accountPubkey: accountPubkey), ""]
        guard let data = try? JSONSerialization.data(withJSONObject: array, options: [.withoutEscapingSlashes]) else { return nil }
        return NIPACHash.sha256Hex(data)
    }

    /// The whole proof event as JSON, for a NIP-01 verifier.
    func proofEventJSON(deviceHex: String, callId: String, accountPubkey: String) -> String? {
        guard let id = Self.proofId(deviceHex: deviceHex, callId: callId, accountPubkey: accountPubkey) else { return nil }
        let event: [String: Any] = [
            "id": id, "pubkey": deviceHex.lowercased(), "created_at": 0, "kind": Self.proofKind,
            "tags": Self.proofTags(callId: callId, accountPubkey: accountPubkey), "content": "", "sig": signature,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: event) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

/// Kind 25052 content: `{"candidate", "sdpMid", "sdpMLineIndex"}`.
struct NIPACIceCandidate: Codable, Equatable {
    let candidate: String
    let sdpMid: String?
    let sdpMLineIndex: Int32

    /// JSONEncoder escapes quotes and backslashes (E18).
    var json: String {
        guard let data = try? JSONEncoder().encode(self) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    static func parse(_ json: String) -> NIPACIceCandidate? {
        try? JSONDecoder().decode(NIPACIceCandidate.self, from: Data(json.utf8))
    }
}

enum NIPACHash {
    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
