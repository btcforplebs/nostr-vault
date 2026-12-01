import Foundation

/// NIP-AC's two layers of remote ICE candidate buffering (B1-B12):
/// - global, by sender: candidates that arrive before a session exists for
///   that peer (still ringing, or the offer is a relay hop behind);
/// - per session: candidates that arrive after the session exists but
///   before `setRemoteDescription` succeeded.
/// Candidates buffered while ringing are kept through Accept. Only
/// candidates `CallCandidatePolicy.incomingAllowed` passes are kept.
/// Pure Foundation (MediaLogicTests).
struct CallIceBuffer {
    /// At most this many held per peer: a stranger can't grow it forever.
    static let perPeerCap = 32
    /// And for at most this many peers at once.
    static let peerCap = 8

    private(set) var global: [String: [NIPACIceCandidate]] = [:]
    private(set) var session: [NIPACIceCandidate] = []
    private(set) var sessionPeer: String?
    private(set) var remoteDescriptionSet = false

    /// A candidate from `peer`. Returns the candidates to hand to WebRTC now
    /// (only once the session's remote description is set).
    mutating func receive(_ candidate: NIPACIceCandidate, from peer: String) -> [NIPACIceCandidate] {
        guard CallCandidatePolicy.incomingAllowed(candidate) else { return [] }
        guard peer == sessionPeer else {
            guard global[peer] != nil || global.count < Self.peerCap else { return [] }
            var held = global[peer, default: []]
            if held.count < Self.perPeerCap { held.append(candidate) }
            global[peer] = held
            return []
        }
        if remoteDescriptionSet { return [candidate] }
        if session.count < Self.perPeerCap { session.append(candidate) }
        return []
    }

    /// A session for `peer` was created: its globally held candidates move
    /// to the session buffer (B3). Other peers' buffers stay (B10).
    mutating func openSession(peer: String) {
        sessionPeer = peer
        remoteDescriptionSet = false
        session.append(contentsOf: global.removeValue(forKey: peer) ?? [])
    }

    /// `setRemoteDescription` succeeded: everything held for the session,
    /// to add with `addIceCandidate` (B4). Later ones pass straight through.
    mutating func remoteDescriptionApplied() -> [NIPACIceCandidate] {
        guard sessionPeer != nil else { return [] }
        remoteDescriptionSet = true
        let out = session
        session = []
        return out
    }

    /// The call ended: drop the session and everything held for its peer.
    mutating func closeSession() {
        if let peer = sessionPeer { global[peer] = nil }
        sessionPeer = nil
        session = []
        remoteDescriptionSet = false
    }

    /// Drops what a peer sent for a call that never became a session.
    mutating func forget(peer: String) {
        global[peer] = nil
    }

    mutating func clear() {
        self = CallIceBuffer()
    }
}
