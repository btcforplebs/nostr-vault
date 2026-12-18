import Foundation

/// What Nostr Vault says to Zeus's FIPSWC door, and how it reads the door's
/// frames (Zeus fork `docs/FIPSWC.md`, "Door wire"). The door is a WebSocket
/// speaking a NIP-01 subset for one wallet:
///
/// - REQ before EVENT, on the same socket: a live sub for client C gets
///   replies only once the socket has sent C's verified 23194.
/// - The REQ filter must name the wallet as the only author and carry `#p`
///   (the door refuses an `#e`-only filter); the reply is matched to our
///   request by its `e` tag here (`NWCReply.isReply`).
/// - NIP-44 only: every request carries `["encryption","nip44_v2"]`.
/// Pure, so MediaLogicTests runs it as it is.
enum FipswcWire {
    static let encryptionTag = ["encryption", "nip44_v2"]

    /// The 23194's tags: the wallet, and NIP-44.
    static func requestTags(wallet: String) -> [[String]] {
        [["p", wallet], encryptionTag]
    }

    /// The live-sub filter for the wallet's replies to client `client`.
    static func replyFilter(wallet: String, client: String) -> [String: Any] {
        ["kinds": [23195], "authors": [wallet], "#p": [client]]
    }

    /// What one door frame means for the request `requestId`.
    enum Frame: Equatable {
        /// `["EVENT", sub, <event>]`: a candidate reply (still to be checked).
        case event
        /// `OK true` for our request.
        case accepted
        /// `OK false` for our request, or `CLOSED` for our sub: the reason.
        case refused(String)
        /// Anything else (EOSE, NOTICE, another id).
        case other
    }

    static func classify(_ frame: [Any], requestId: String, subId: String) -> Frame {
        guard let type = frame.first as? String else { return .other }
        switch type {
        case "EVENT":
            return frame.count >= 3 && frame[2] is [String: Any] ? .event : .other
        case "OK":
            guard frame.count >= 3, frame[1] as? String == requestId else { return .other }
            if let ok = frame[2] as? Bool, ok { return .accepted }
            return .refused(frame.count >= 4 ? (frame[3] as? String ?? "") : "")
        case "CLOSED":
            guard frame.count >= 2, frame[1] as? String == subId else { return .other }
            return .refused(frame.count >= 3 ? (frame[2] as? String ?? "") : "")
        default:
            return .other
        }
    }

    /// A refusal ends the request at once: the door will never answer it.
    /// `revoked` for an unknown connection, `zeusAsleep` for anything else
    /// (a door that can't take the request now).
    static func failure(forRefusal reason: String) -> FipswcFailure {
        FipswcFailure(state: FipswcState.state(forDoorRefusal: reason) ?? .zeusAsleep)
    }
}
