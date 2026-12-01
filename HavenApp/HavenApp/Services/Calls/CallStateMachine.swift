import Foundation

// NIP-AC's one-to-one call state machine (nips #2301, plan
// RESEARCH/NV_CALLS_NIP_AC_PLAN_2026_11_30.md §4). Pure: it never sends,
// rings or touches WebRTC itself. Every input returns the `CallEffect`s the
// caller (`CallService`) carries out, so the whole table (S1-S29, R1-R7) is
// tested without a network. Android twin: CallStateMachine.kt.
//
// Logen's rules (go 26ee9eed) enforced here:
// - the callee rings only for someone it follows (`trusted`), else silence;
// - no candidate before Accept: SDP is scrubbed of addresses, and local
//   candidates are held until the answer is sent (callee) or received
//   (caller), then go out one by one through `CallCandidatePolicy`;
// - ring and stale times come from settings (`CallSettings`);
// - a failed connect ends with a reason;
// - every end emits exactly one `.release`.

enum CallEndReason: Equatable {
    case hangup              // you hung up
    case peerHangup          // they hung up (or cancelled while ringing)
    case rejected            // you declined
    case peerRejected        // they declined
    case busy                // they were on another call
    case noAnswer            // your call rang out
    case missed              // their call rang out
    case answeredElsewhere   // you answered on another device
    case rejectedElsewhere   // you declined on another device
    case connectFailed(String)
}

enum CallPhase: Equatable {
    case idle
    case offering
    case incoming
    case connecting
    case connected
    case ended(CallEndReason)

    var isActive: Bool {
        switch self {
        case .idle, .ended: return false
        default: return true
        }
    }
}

struct CallSession: Equatable {
    let callId: String
    let peer: String
    let type: CallMediaType
    let isCaller: Bool
    /// The caller's SDP offer, kept while ringing (callee only).
    var remoteOffer: String?
    /// The peer's `fips` tag, and whether its device proof checked out.
    var remoteFips: NIPACFipsTag?
    var remoteFipsVerified = false
    /// This device's tag, on the offer (caller) or the answer (callee).
    var ownFips: NIPACFipsTag?
    /// Decided at Accept (callee) or on the answer (caller): `CallPath.pick`.
    var path: CallPath = .stunOnly
}

enum CallTimer: Equatable {
    case ring       // the ring setting: the call rang out
    case connect    // no direct link this long after Accept/answer
    case idle       // `ended` shows its reason, then back to idle
}

enum CallEffect: Equatable {
    case send(NIPACOutgoing)
    /// Show the incoming call and ring.
    case ring(CallSession)
    case stopRinging
    /// Build the peer connection. Caller: create the offer. Callee: apply
    /// `remoteOffer` and create the answer.
    case startMedia(CallSession)
    /// Apply the peer's SDP answer (first answer, or a renegotiation's).
    case applyAnswer(String)
    /// The peer renegotiated: apply this offer and create an answer.
    case remoteRenegotiate(String)
    case addRemoteCandidates([NIPACIceCandidate])
    case schedule(CallTimer, callId: String, seconds: Int)
    /// Stop every track, close the peer connection, revoke any engine grant,
    /// restore audio. Emitted once per call, on every way a call ends.
    case release(callId: String)
}

struct CallStateMachine {
    struct Settings: Equatable {
        var ringSeconds: Int = CallSettings.defaultRingSeconds
        var staleSeconds: Int = CallSettings.defaultStaleSeconds
        /// No direct link after this long in `connecting`: fail with a reason.
        var connectSeconds: Int = 20
        var endedSeconds: Int = 2
    }

    static let connectFailedReason = "Couldn't connect directly. Their network or yours blocks direct calls."
    static let seenCap = 512
    static let heldCandidateCap = 32

    let ownPubkey: String
    var settings: Settings

    private(set) var phase: CallPhase = .idle
    private(set) var session: CallSession?
    private(set) var remoteCandidates = CallIceBuffer()
    /// Local candidates waiting for the answer (no candidate before Accept).
    private(set) var heldLocalCandidates: [NIPACIceCandidate] = []
    private var offerSent = false
    private var answerSent = false
    private var answerReceived = false
    private var awaitingRenegotiationAnswer = false
    private var owesRenegotiationAnswer = false
    private var seen: [String] = []
    private var seenSet: Set<String> = []
    /// Calls that ended here: a re-sent offer for one never rings again.
    private var endedCallIds: [String] = []

    init(ownPubkey: String, settings: Settings = Settings()) {
        self.ownPubkey = ownPubkey.lowercased()
        self.settings = settings
    }

    /// The higher pubkey's renegotiation wins a glare; the lower rolls back (R6).
    static func winsGlare(own: String, peer: String) -> Bool {
        own.lowercased() > peer.lowercased()
    }

    // MARK: - Your actions

    /// `ownFips`: this device's tag when it may take the FIPS path
    /// (`CallPath.mayOffer`); it goes on the offer.
    mutating func initiate(peer: String, type: CallMediaType, callId: String = UUID().uuidString.lowercased(),
                           ownFips: NIPACFipsTag? = nil) -> [CallEffect] {
        let peer = peer.lowercased()
        guard phase == .idle, peer != ownPubkey, !peer.isEmpty else { return [] }
        var new = CallSession(callId: callId, peer: peer, type: type, isCaller: true)
        new.ownFips = ownFips
        startSession(new)
        phase = .offering
        remoteCandidates.openSession(peer: peer)
        return [.startMedia(new), .schedule(.ring, callId: callId, seconds: settings.ringSeconds)]
    }

    /// `ownFips`: this device's tag when it may take the FIPS path. Taken
    /// only if the caller's verified tag is there too; then it goes on the
    /// answer, else nothing about the device leaves.
    mutating func accept(ownFips: NIPACFipsTag? = nil) -> [CallEffect] {
        guard phase == .incoming, var session else { return [] }
        session.path = CallPath.pick(ownTagged: ownFips != nil, remote: session.remoteFips,
                                     remoteVerified: session.remoteFipsVerified)
        session.ownFips = session.path.isFips ? ownFips : nil
        self.session = session
        phase = .connecting
        // Candidates that came in while ringing move into the session (B8).
        remoteCandidates.openSession(peer: session.peer)
        return [.stopRinging, .startMedia(session),
                .schedule(.connect, callId: session.callId, seconds: settings.connectSeconds)]
    }

    mutating func reject() -> [CallEffect] {
        guard phase == .incoming, let session else { return [] }
        // Signed once, wrapped to the peer and to you (your other devices stop).
        return [.send(NIPACOutgoing(kind: .reject, callId: session.callId, content: "",
                                    recipients: [session.peer], wrapTo: [session.peer, ownPubkey]))]
            + end(.rejected)
    }

    /// Hang up from any state: a ringing call is declined, idle is a no-op.
    mutating func hangup() -> [CallEffect] {
        switch phase {
        case .incoming: return reject()
        case .offering, .connecting, .connected: return sendHangup("") + end(.hangup)
        case .idle, .ended: return []
        }
    }

    mutating func reset() -> [CallEffect] {
        let release: [CallEffect] = phase.isActive ? session.map { [.release(callId: $0.callId)] } ?? [] : []
        let stop: [CallEffect] = phase == .incoming ? [.stopRinging] : []
        clearSession()
        phase = .idle
        return stop + release
    }

    // MARK: - From the media layer

    /// WebRTC made a local description: the offer (caller), the answer
    /// (callee, or to a renegotiation). Sent with every address scrubbed.
    mutating func localDescriptionReady(_ sdp: String) -> [CallEffect] {
        guard let session else { return [] }
        let clean = CallCandidatePolicy.scrubSDP(sdp)
        switch phase {
        case .offering where session.isCaller && !offerSent:
            offerSent = true
            return [.send(NIPACOutgoing(kind: .offer, callId: session.callId, content: clean,
                                        recipients: [session.peer], wrapTo: [session.peer],
                                        callType: session.type, extraTags: session.ownFips.map { [$0.tag] } ?? []))]
        case .connecting where !session.isCaller && !answerSent:
            answerSent = true
            // Wrapped to you too: your other devices stop ringing (answered
            // elsewhere). The SDP has no address in it (scrubbed above).
            return [.send(NIPACOutgoing(kind: .answer, callId: session.callId, content: clean,
                                        recipients: [session.peer], wrapTo: [session.peer, ownPubkey],
                                        extraTags: session.ownFips.map { [$0.tag] } ?? []))]
                + flushHeldCandidates()
        case .connecting, .connected:
            guard owesRenegotiationAnswer else { return [] }
            owesRenegotiationAnswer = false
            return [.send(NIPACOutgoing(kind: .answer, callId: session.callId, content: clean,
                                        recipients: [session.peer], wrapTo: [session.peer]))]
        default:
            return []
        }
    }

    /// You renegotiate (video on/off): a new offer as kind 25055.
    mutating func localRenegotiationReady(_ sdp: String) -> [CallEffect] {
        guard phase == .connecting || phase == .connected, let session else { return [] }
        awaitingRenegotiationAnswer = true
        return [.send(NIPACOutgoing(kind: .renegotiate, callId: session.callId,
                                    content: CallCandidatePolicy.scrubSDP(sdp),
                                    recipients: [session.peer], wrapTo: [session.peer]))]
    }

    /// The glare loser rolled its own offer back: no answer is coming for it.
    mutating func localRenegotiationRolledBack() {
        awaitingRenegotiationAnswer = false
    }

    /// A local ICE candidate. Held until the answer is sent or received; only
    /// public server-reflexive UDP ever leaves (`CallCandidatePolicy`).
    mutating func localCandidate(_ candidate: NIPACIceCandidate) -> [CallEffect] {
        guard phase.isActive, let session, !session.path.isFips,
              let allowed = CallCandidatePolicy.outgoing(candidate) else { return [] }
        guard mayTrickle else {
            if heldLocalCandidates.count < Self.heldCandidateCap { heldLocalCandidates.append(allowed) }
            return []
        }
        return [.send(candidateEvent(allowed, session: session))]
    }

    /// `setRemoteDescription` succeeded: candidates held for it go in (B4).
    mutating func remoteDescriptionApplied() -> [CallEffect] {
        guard phase.isActive else { return [] }
        let ready = remoteCandidates.remoteDescriptionApplied()
        return ready.isEmpty ? [] : [.addRemoteCandidates(ready)]
    }

    mutating func mediaConnected() -> [CallEffect] {
        guard phase == .connecting else { return [] }
        phase = .connected
        return []
    }

    /// ICE failed, the link dropped, or the media layer could not start.
    mutating func mediaFailed(_ reason: String) -> [CallEffect] {
        switch phase {
        case .offering, .connecting, .connected:
            return sendHangup(reason) + end(.connectFailed(reason))
        default:
            return []
        }
    }

    mutating func timerFired(_ timer: CallTimer, callId: String) -> [CallEffect] {
        guard session?.callId == callId else { return [] }
        switch (timer, phase) {
        case (.ring, .offering):
            return sendHangup("timeout") + end(.noAnswer)
        case (.ring, .incoming):
            // Rang out: nothing is sent, so an unanswered caller learns nothing.
            return end(.missed)
        case (.connect, .connecting):
            // The engine's words on the FIPS path; it never falls back.
            return mediaFailed(session?.path.isFips == true ? CallFipsFailure.noDirectPath.reason : Self.connectFailedReason)
        case (.idle, .ended):
            clearSession()
            phase = .idle
            return []
        default:
            return []
        }
    }

    // MARK: - From relays

    /// An unwrapped, signature-checked NIP-AC event. `trusted` says whether
    /// its sender may ring you (you follow them, not blocked or muted).
    /// `verifyFips`: whether a `fips` tag's device proof holds for that call
    /// and sender (`CallFipsLink.verify`); none means no FIPS path.
    mutating func receive(_ event: NIPACEvent, now: Int64, trusted: (String) -> Bool,
                          verifyFips: (NIPACFipsTag, String, String) -> Bool = { _, _, _ in false }) -> [CallEffect] {
        // Stale (or too far ahead) events never act (S12).
        guard abs(now - event.createdAt) <= Int64(settings.staleSeconds) else { return [] }
        // The same event from several relays acts once (S13).
        guard remember(event.id) else { return [] }
        // Your other devices' answer/reject is signed once with the peer in
        // `p` and wrapped to you too (as web does), so self events are read
        // before the "addressed to you" check.
        if event.sender == ownPubkey { return receiveFromSelf(event) }
        guard event.recipients.contains(ownPubkey) else { return [] }

        let fipsOK = event.fips.map { verifyFips($0, event.callId, event.sender) } ?? false
        switch event.kind {
        case .offer: return receiveOffer(event, trusted: trusted, fipsOK: fipsOK)
        case .answer: return receiveAnswer(event, fipsOK: fipsOK)
        case .iceCandidate: return receiveCandidate(event, trusted: trusted)
        case .hangup: return receiveHangup(event)
        case .reject: return receiveReject(event)
        case .renegotiate: return receiveRenegotiate(event)
        }
    }

    // MARK: - Receive helpers

    /// Your own events come back from the relays. Only an answer or reject
    /// for the call ringing here means anything: another of your devices took
    /// it (S14-S17).
    private mutating func receiveFromSelf(_ event: NIPACEvent) -> [CallEffect] {
        guard phase == .incoming, event.callId == session?.callId else { return [] }
        switch event.kind {
        case .answer: return end(.answeredElsewhere)
        case .reject: return end(.rejectedElsewhere)
        default: return []
        }
    }

    private mutating func receiveOffer(_ event: NIPACEvent, trusted: (String) -> Bool, fipsOK: Bool) -> [CallEffect] {
        // Strangers, group calls: dropped without a word (S2).
        guard !event.isGroupCall, trusted(event.sender),
              let type = event.callType, !endedCallIds.contains(event.callId) else { return [] }
        guard phase == .idle else {
            // The caller re-sending its offer for the call that rings here.
            if event.callId == session?.callId { return [] }
            // Busy (S11): reject the new call, keep this one.
            return [.send(NIPACOutgoing(kind: .reject, callId: event.callId, content: "busy",
                                        recipients: [event.sender], wrapTo: [event.sender]))]
        }
        var new = CallSession(callId: event.callId, peer: event.sender, type: type, isCaller: false,
                              remoteOffer: event.content, remoteFips: event.fips)
        new.remoteFipsVerified = fipsOK
        startSession(new)
        phase = .incoming
        return [.ring(new), .schedule(.ring, callId: new.callId, seconds: settings.ringSeconds)]
    }

    private mutating func receiveAnswer(_ event: NIPACEvent, fipsOK: Bool) -> [CallEffect] {
        guard var current = session, isFromPeer(event, current) else { return [] }
        switch phase {
        case .offering:
            phase = .connecting
            answerReceived = true
            current.remoteFips = event.fips
            current.remoteFipsVerified = fipsOK
            current.path = CallPath.pick(ownTagged: current.ownFips != nil, remote: event.fips, remoteVerified: fipsOK)
            session = current
            // The engine carries it: nothing WebRTC gathered leaves.
            if current.path.isFips { heldLocalCandidates = [] }
            return [.applyAnswer(event.content),
                    .schedule(.connect, callId: current.callId, seconds: settings.connectSeconds)]
                + flushHeldCandidates()
        case .connecting, .connected:
            // The answer to your renegotiation (R5); a stray one is ignored.
            guard awaitingRenegotiationAnswer else { return [] }
            awaitingRenegotiationAnswer = false
            return [.applyAnswer(event.content)]
        default:
            return []
        }
    }

    private mutating func receiveCandidate(_ event: NIPACEvent, trusted: (String) -> Bool) -> [CallEffect] {
        guard let candidate = NIPACIceCandidate.parse(event.content) else { return [] }
        if let current = session, current.peer == event.sender {
            guard current.callId == event.callId, phase.isActive, !current.path.isFips else { return [] }
        } else if !trusted(event.sender) {
            // Only someone who may ring you gets anything held for later.
            return []
        }
        let ready = remoteCandidates.receive(candidate, from: event.sender)
        return ready.isEmpty ? [] : [.addRemoteCandidates(ready)]
    }

    private mutating func receiveHangup(_ event: NIPACEvent) -> [CallEffect] {
        guard let current = session, isFromPeer(event, current), phase.isActive else { return [] }
        return end(.peerHangup)
    }

    private mutating func receiveReject(_ event: NIPACEvent) -> [CallEffect] {
        guard let current = session, isFromPeer(event, current), phase == .offering else { return [] }
        return end(event.content == "busy" ? .busy : .peerRejected)
    }

    private mutating func receiveRenegotiate(_ event: NIPACEvent) -> [CallEffect] {
        guard let current = session, isFromPeer(event, current),
              phase == .connecting || phase == .connected else { return [] }
        owesRenegotiationAnswer = true
        return [.remoteRenegotiate(event.content)]
    }

    // MARK: - Internals

    private func isFromPeer(_ event: NIPACEvent, _ current: CallSession) -> Bool {
        event.sender == current.peer && event.callId == current.callId
    }

    /// Caller: after the answer came. Callee: after the answer went.
    private var mayTrickle: Bool {
        guard let session, phase == .connecting || phase == .connected, !session.path.isFips else { return false }
        return session.isCaller ? answerReceived : answerSent
    }

    private mutating func flushHeldCandidates() -> [CallEffect] {
        guard mayTrickle, let session else { return [] }
        let out = heldLocalCandidates.map { CallEffect.send(candidateEvent($0, session: session)) }
        heldLocalCandidates = []
        return out
    }

    private func candidateEvent(_ candidate: NIPACIceCandidate, session: CallSession) -> NIPACOutgoing {
        NIPACOutgoing(kind: .iceCandidate, callId: session.callId, content: candidate.json,
                      recipients: [session.peer], wrapTo: [session.peer])
    }

    private func sendHangup(_ reason: String) -> [CallEffect] {
        guard let session else { return [] }
        return [.send(NIPACOutgoing(kind: .hangup, callId: session.callId, content: reason,
                                    recipients: [session.peer], wrapTo: [session.peer]))]
    }

    /// Every way a call ends comes through here: one `.release`, then the
    /// reason shows for `endedSeconds` before idle.
    private mutating func end(_ reason: CallEndReason) -> [CallEffect] {
        guard phase.isActive, let session else { return [] }
        let wasRinging = phase == .incoming
        phase = .ended(reason)
        endedCallIds.append(session.callId)
        if endedCallIds.count > 64 { endedCallIds.removeFirst() }
        remoteCandidates.closeSession()
        heldLocalCandidates = []
        // A failure's reason stays up long enough to read.
        let shown: Int
        if case .connectFailed = reason { shown = max(settings.endedSeconds, 5) } else { shown = settings.endedSeconds }
        return (wasRinging ? [.stopRinging] : [])
            + [.release(callId: session.callId),
               .schedule(.idle, callId: session.callId, seconds: shown)]
    }

    private mutating func startSession(_ new: CallSession) {
        clearSession()
        session = new
    }

    private mutating func clearSession() {
        if let peer = session?.peer { remoteCandidates.forget(peer: peer) }
        remoteCandidates.closeSession()
        session = nil
        heldLocalCandidates = []
        offerSent = false
        answerSent = false
        answerReceived = false
        awaitingRenegotiationAnswer = false
        owesRenegotiationAnswer = false
    }

    private mutating func remember(_ id: String) -> Bool {
        guard seenSet.insert(id).inserted else { return false }
        seen.append(id)
        if seen.count > Self.seenCap {
            seenSet.remove(seen.removeFirst())
        }
        return true
    }
}
