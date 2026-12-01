import Foundation
import Combine

/// What carries a call's media: `CallMedia` (WebRTC). Without one,
/// `CallService` ends any call that reaches media with a reason instead of
/// hanging.
@MainActor
protocol CallMediaDriving: AnyObject {
    /// Caller: create the offer. Callee: apply `session.remoteOffer`, answer.
    func start(_ session: CallSession, service: CallService)
    func applyAnswer(_ sdp: String)
    func applyRenegotiation(_ sdp: String)
    func addRemoteCandidates(_ candidates: [NIPACIceCandidate])
    /// Stop every track, close the peer connection, restore audio. Must be
    /// safe to call more than once.
    func releaseCall()
}

/// Ring and incoming-call UI hooks (A4 fills them in).
@MainActor
protocol CallRinging: AnyObject {
    func startRinging(_ session: CallSession)
    func stopRinging()
}

/// Runs the one call this device can be in: feeds relay events and your
/// taps into `CallStateMachine` and carries out its effects. The phase and
/// session are published for the call UI (A4).
/// Android twin: CallService.kt (its `CallService` foreground service is D1).
@MainActor
final class CallService: ObservableObject {
    static let shared = CallService()

    /// Calls are on (A4). False would mean no listener, no relay sockets
    /// and no call buttons.
    static let isAvailable = true

    @Published private(set) var phase: CallPhase = .idle
    @Published private(set) var session: CallSession?

    /// WebRTC (A3). A test can swap in another driver.
    var media: CallMediaDriving? = CallMedia.shared
    weak var ringer: CallRinging? = CallRinger.shared
    /// The engine side of the FIPS path (`CallPath`).
    var fipsLink: CallFipsLink? = CallFipsEngine.shared

    let signaling = CallSignaling()
    /// The active account's hex pubkey the machine runs for (glare, R6).
    var ownPubkey: String { machine.ownPubkey }
    private var machine = CallStateMachine(ownPubkey: "")
    private var timers: [String: Task<Void, Never>] = [:]
    /// Calls whose `release` already ran (one per call, belt and braces).
    private var released: Set<String> = []

    private init() {
        signaling.onEvent = { [weak self] event in self?.receive(event) }
    }

    // MARK: - Lifecycle

    /// Starts listening for calls to `account` (called alongside the DM
    /// listener). A different account ends any call first.
    func startIfAvailable(account: String) {
        guard Self.isAvailable, !account.isEmpty else { return }
        CallPresenter.shared.install()
        if machine.ownPubkey != account.lowercased() {
            run(machine.reset())
            machine = CallStateMachine(ownPubkey: account, settings: CallSettings.machineSettings())
            publish()
        }
        signaling.start(account: account, relays: DMService.shared.ownDMInboxRelays())
    }

    func stop() {
        run(machine.reset())
        publish()
        signaling.stop()
    }

    // MARK: - Your actions

    func call(_ peer: String, type: CallMediaType) {
        refreshSettings()
        let callId = UUID().uuidString.lowercased()
        run(machine.initiate(peer: peer, type: type, callId: callId, ownFips: ownFips(callId: callId, type: type)))
    }

    func accept() {
        guard let session = machine.session else { return }
        run(machine.accept(ownFips: ownFips(callId: session.callId, type: session.type)))
    }
    func decline() { run(machine.reject()) }
    func hangup() { run(machine.hangup()) }

    /// This device's `fips` tag when it may take the FIPS path for this call.
    private func ownFips(callId: String, type: CallMediaType) -> NIPACFipsTag? {
        guard let link = fipsLink,
              CallPath.mayOffer(engineReady: link.isReady, type: type, callId: callId) else { return nil }
        return link.ownTag(callId: callId, accountPubkey: machine.ownPubkey)
    }

    // MARK: - From the media layer

    func localDescriptionReady(_ sdp: String) { run(machine.localDescriptionReady(sdp)) }
    func localRenegotiationReady(_ sdp: String) { run(machine.localRenegotiationReady(sdp)) }
    func localRenegotiationRolledBack() { machine.localRenegotiationRolledBack() }
    func localCandidate(_ candidate: NIPACIceCandidate) { run(machine.localCandidate(candidate)) }
    func remoteDescriptionApplied() { run(machine.remoteDescriptionApplied()) }
    func mediaConnected() { run(machine.mediaConnected()) }
    func mediaFailed(_ reason: String) { run(machine.mediaFailed(reason)) }

    // MARK: - Internals

    private func receive(_ event: NIPACEvent) {
        refreshSettings()
        let now = Int64(Date().timeIntervalSince1970)
        let link = fipsLink
        run(machine.receive(event, now: now, trusted: Self.mayRing,
                            verifyFips: { tag, callId, sender in link?.verify(tag, callId: callId, accountPubkey: sender) ?? false }))
    }

    /// Logen: the callee must follow the caller. Blocked or muted people
    /// never ring, followed or not.
    static func mayRing(_ pubkey: String) -> Bool {
        guard FeedService.shared.followedPubkeySet.contains(pubkey) else { return false }
        if ConfigService.shared.activeAccountBlockedHexPubkeys.contains(pubkey) { return false }
        // Public blocks are in the blocked set; private ones live here.
        return !MuteListStore.shared.active.privatePubkeys.contains(pubkey)
    }

    private func refreshSettings() {
        let fresh = CallSettings.machineSettings()
        machine.settings.ringSeconds = fresh.ringSeconds
        machine.settings.staleSeconds = fresh.staleSeconds
    }

    private func run(_ effects: [CallEffect]) {
        for effect in effects { perform(effect) }
        publish()
    }

    private func publish() {
        if phase != machine.phase { phase = machine.phase }
        if session != machine.session { session = machine.session }
    }

    private func perform(_ effect: CallEffect) {
        switch effect {
        case .send(let outgoing):
            Task { await signaling.send(outgoing) }
        case .ring(let session):
            ringer?.startRinging(session)
        case .stopRinging:
            ringer?.stopRinging()
        case .startMedia(let session):
            released.remove(session.callId)
            guard let media else {
                // No media layer in this build: end now, with a reason.
                run(machine.mediaFailed("Calls aren't available on this device."))
                return
            }
            media.start(session, service: self)
        case .applyAnswer(let sdp):
            media?.applyAnswer(sdp)
        case .remoteRenegotiate(let sdp):
            media?.applyRenegotiation(sdp)
        case .addRemoteCandidates(let candidates):
            media?.addRemoteCandidates(candidates)
        case .schedule(let timer, let callId, let seconds):
            schedule(timer, callId: callId, seconds: seconds)
        case .release(let callId):
            guard released.insert(callId).inserted else { return }
            for task in timers.values { task.cancel() }
            timers = [:]
            ringer?.stopRinging()
            media?.releaseCall()
        }
    }

    private func schedule(_ timer: CallTimer, callId: String, seconds: Int) {
        let key = "\(timer)|\(callId)"
        timers[key]?.cancel()
        timers[key] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, seconds)) * 1_000_000_000)
            guard let self, !Task.isCancelled else { return }
            self.timers[key] = nil
            self.run(self.machine.timerFired(timer, callId: callId))
        }
    }
}
