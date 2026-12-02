import Foundation
import AVFoundation
@preconcurrency import WebRTC

/// A call's media over WebRTC (A3). One peer connection per call, built on
/// `start` and torn down by `release`, which every way a call ends reaches
/// exactly once (`CallStateMachine`) and which is safe to call again.
///
/// Native ↔ native voice calls take the FIPS path when both sides offer it
/// (`CallPath`); everything else is STUN-only. What may leave about
/// this device's network is decided by `CallCandidatePolicy` in the state
/// machine, so this file hands it every candidate and SDP as WebRTC made it.
/// Android twin: CallMedia.kt (D3).
@MainActor
final class CallMedia: NSObject, ObservableObject, CallMediaDriving {
    static let shared = CallMedia()

    /// For the call screen (A4).
    @Published private(set) var localVideo: RTCVideoTrack?
    @Published private(set) var remoteVideo: RTCVideoTrack?
    @Published private(set) var isMuted = false
    @Published private(set) var isCameraOn = false

    private var peer: RTCPeerConnection?
    private var audioTrack: RTCAudioTrack?
    private var capturer: RTCCameraVideoCapturer?
    private weak var service: CallService?
    private var session: CallSession?
    private var disconnectGrace: Task<Void, Never>?
    private let audio = CallAudioSession()
    /// The engine's call door (F2, `CallFipsEngine`); see `CallPath`.
    var fipsLink: CallFipsLink? = CallFipsEngine.shared
    /// The call whose engine door is open, to revoke on release.
    private var fipsCallId: String?
    private var fipsWatch: Task<Void, Never>?

    static let lostReason = "Connection lost."
    static let micOffReason = "Microphone access is off. Turn it on in Settings to make calls."

    // MARK: - CallMediaDriving

    func start(_ session: CallSession, service: CallService) {
        releaseCall()
        self.session = session
        self.service = service
        Task { @MainActor in
            guard await Self.mayUseMicrophone() else {
                service.mediaFailed(Self.micOffReason)
                return
            }
            let wantsCamera = session.type == .video ? await Self.mayUseCamera() : false
            // The call may have ended while the permission sheet was up.
            guard self.session?.callId == session.callId, service.session?.callId == session.callId else { return }
            self.build(session, camera: wantsCamera)
        }
    }

    func applyAnswer(_ sdp: String) {
        guard let peer else { return }
        peer.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: remoteSDP(sdp))) { [weak self] error in
            Task { @MainActor in
                guard let self, self.peer === peer else { return }
                if error != nil { self.service?.mediaFailed("The call couldn't be set up."); return }
                self.service?.remoteDescriptionApplied()
                self.openFipsDoorIfNeeded(on: peer)
            }
        }
    }

    func applyRenegotiation(_ sdp: String) {
        guard let peer, let session, let service else { return }
        let offer = RTCSessionDescription(type: .offer, sdp: remoteSDP(sdp))
        if peer.signalingState == .haveLocalOffer {
            // Glare (R6): the higher pubkey's offer wins; the loser rolls back.
            if CallStateMachine.winsGlare(own: service.ownPubkey, peer: session.peer) { return }
            peer.setLocalDescription(RTCSessionDescription(type: .rollback, sdp: "")) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.peer === peer else { return }
                    self.service?.localRenegotiationRolledBack()
                    self.answer(offer, on: peer)
                }
            }
            return
        }
        answer(offer, on: peer)
    }

    /// The peer's SDP as WebRTC may see it. On the FIPS path the only
    /// candidate is the engine's door, so any address the peer put in its
    /// offer or answer is taken out before it can become a remote candidate.
    private func remoteSDP(_ sdp: String, fips: Bool? = nil) -> String {
        (fips ?? (service?.session?.path.isFips == true)) ? CallCandidatePolicy.scrubSDP(sdp) : sdp
    }

    func addRemoteCandidates(_ candidates: [NIPACIceCandidate]) {
        // The FIPS path's only candidate is the engine's loopback door.
        guard let peer, service?.session?.path.isFips != true else { return }
        for c in candidates {
            peer.add(RTCIceCandidate(sdp: c.candidate, sdpMLineIndex: c.sdpMLineIndex, sdpMid: c.sdpMid)) { _ in }
        }
    }

    func releaseCall() {
        if let callId = fipsCallId { fipsLink?.revoke(callId: callId) }
        fipsCallId = nil
        fipsWatch?.cancel()
        fipsWatch = nil
        disconnectGrace?.cancel()
        disconnectGrace = nil
        // The screen lets go at once; the WebRTC teardown runs off the main
        // thread. Its calls wait on WebRTC's own threads, which a wedged
        // audio device can hold for good (sim with a Continuity mic as the
        // Mac's input, 2026-12-01): on main that froze the app after hang-up.
        let capturer = self.capturer, localVideo = self.localVideo, audioTrack = self.audioTrack
        let peer = self.peer
        self.capturer = nil
        self.localVideo = nil
        self.remoteVideo = nil
        self.audioTrack = nil
        self.peer = nil
        session = nil
        isMuted = false
        isCameraOn = false
        peer?.delegate = nil
        Self.teardown.async {
            capturer?.stopCapture()
            localVideo?.isEnabled = false
            audioTrack?.isEnabled = false
            peer?.close()
        }
        audio.end()
        CallMediaPause.callEnded()
    }

    /// Serial, so one call's teardown finishes before the next one's.
    private static let teardown = DispatchQueue(label: "nv.calls.teardown")

    // MARK: - Your controls (A4)

    func setMuted(_ muted: Bool) {
        isMuted = muted
        audioTrack?.isEnabled = !muted
    }

    func setCameraOn(_ on: Bool) {
        isCameraOn = on && localVideo != nil
        localVideo?.isEnabled = isCameraOn
    }

    // MARK: - Building

    private func build(_ session: CallSession, camera: Bool) {
        let factory = CallWebRTC.factory
        // Callee: the path was decided at Accept. Caller: on the answer.
        guard let peer = factory.peerConnection(with: CallWebRTC.configuration(fips: session.path.isFips), constraints: CallWebRTC.constraints(),
                                                delegate: self) else {
            service?.mediaFailed("The call couldn't be set up.")
            return
        }
        self.peer = peer
        CallMediaPause.callBegan()
        audio.begin(video: session.type == .video)

        let source = factory.audioSource(with: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil))
        let track = factory.audioTrack(with: source, trackId: "nv-audio")
        peer.add(track, streamIds: ["nv"])
        audioTrack = track

        if session.type == .video {
            let videoSource = factory.videoSource()
            let video = factory.videoTrack(with: videoSource, trackId: "nv-video")
            peer.add(video, streamIds: ["nv"])
            localVideo = video
            if camera { startCamera(videoSource) }
            isCameraOn = camera
            video.isEnabled = camera
        }

        if session.isCaller {
            peer.offer(for: CallWebRTC.constraints()) { [weak self] sdp, _ in
                Task { @MainActor in self?.setLocal(sdp, on: peer) }
            }
        } else if let offer = session.remoteOffer {
            answer(RTCSessionDescription(type: .offer, sdp: remoteSDP(offer, fips: session.path.isFips)), on: peer)
        } else {
            service?.mediaFailed("The call couldn't be set up.")
        }
    }

    private func answer(_ offer: RTCSessionDescription, on peer: RTCPeerConnection) {
        peer.setRemoteDescription(offer) { [weak self] error in
            Task { @MainActor in
                guard let self, self.peer === peer else { return }
                guard error == nil else { self.service?.mediaFailed("The call couldn't be set up."); return }
                self.service?.remoteDescriptionApplied()
                self.openFipsDoorIfNeeded(on: peer)
                peer.answer(for: CallWebRTC.constraints()) { sdp, _ in
                    Task { @MainActor in self.setLocal(sdp, on: peer) }
                }
            }
        }
    }

    private func setLocal(_ sdp: RTCSessionDescription?, on peer: RTCPeerConnection) {
        guard self.peer === peer, let sdp else {
            if self.peer === peer { service?.mediaFailed("The call couldn't be set up.") }
            return
        }
        peer.setLocalDescription(sdp) { [weak self] error in
            Task { @MainActor in
                guard let self, self.peer === peer else { return }
                guard error == nil else { self.service?.mediaFailed("The call couldn't be set up."); return }
                self.service?.localDescriptionReady(sdp.sdp)
            }
        }
    }

    private func startCamera(_ source: RTCVideoSource) {
        let capturer = RTCCameraVideoCapturer(delegate: source)
        self.capturer = capturer
        let devices = RTCCameraVideoCapturer.captureDevices()
        guard let device = devices.first(where: { $0.position == .front }) ?? devices.first,
              let format = Self.format(for: device) else { return }
        let fps = Int(format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 30)
        capturer.startCapture(with: device, format: format, fps: min(fps, 30))
    }

    /// The smallest format at least 640 wide: calls are small on screen and
    /// a direct link's upload is often the limit.
    private static func format(for device: AVCaptureDevice) -> AVCaptureDevice.Format? {
        let formats = RTCCameraVideoCapturer.supportedFormats(for: device)
        func width(_ f: AVCaptureDevice.Format) -> Int32 { CMVideoFormatDescriptionGetDimensions(f.formatDescription).width }
        return formats.filter { width($0) >= 640 }.min(by: { width($0) < width($1) }) ?? formats.last
    }

    // MARK: - FIPS path

    /// After Accept (callee) or the answer (caller), on the FIPS path only:
    /// the engine may now punch to that one device key, and WebRTC gets one
    /// candidate, the engine's 127.0.0.1 door, added here and never sent.
    /// No door, or a link that never goes direct or drops, ends the call
    /// with the engine's reason ("No direct path."); never a seed, never STUN.
    private func openFipsDoorIfNeeded(on peer: RTCPeerConnection) {
        guard let fipsLink, let current = service?.session, case .fips(let device) = current.path,
              fipsCallId == nil else { return }
        let callId = current.callId
        fipsCallId = callId
        Task { @MainActor in
            let result = await fipsLink.open(deviceNpub: device, callId: callId, dial: current.isCaller)
            // Hung up while the door was opening: release's revoke may have run
            // before the engine made the grant, so revoke again now.
            guard self.peer === peer, self.fipsCallId == callId else {
                fipsLink.revoke(callId: callId)
                return
            }
            switch result {
            case .failure(let failure):
                self.service?.mediaFailed(failure.reason)
            case .success(let port):
                let line = "candidate:1 1 udp 2130706431 127.0.0.1 \(port) typ host"
                peer.add(RTCIceCandidate(sdp: line, sdpMLineIndex: 0, sdpMid: "0")) { _ in }
                self.watchFipsLink(callId: callId, peer: peer)
            }
        }
    }

    /// The engine says when the punch gave up or a direct link dropped.
    private func watchFipsLink(callId: String, peer: RTCPeerConnection) {
        fipsWatch?.cancel()
        fipsWatch = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, self.peer === peer, let link = self.fipsLink else { return }
                if let reason = await link.failure(callId: callId) {
                    guard self.peer === peer else { return }
                    self.service?.mediaFailed(reason)
                    return
                }
            }
        }
    }

    // MARK: - Permissions

    private static func mayUseMicrophone() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    private static func mayUseCamera() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video)
        default: return false
        }
    }

    // MARK: - Link state

    private func iceChanged(_ state: RTCIceConnectionState, on peer: RTCPeerConnection) {
        guard self.peer === peer else { return }
        switch state {
        case .connected, .completed:
            disconnectGrace?.cancel()
            disconnectGrace = nil
            service?.mediaConnected()
        case .failed:
            let fips = service?.session?.path.isFips == true
            service?.mediaFailed(fips ? CallFipsFailure.noDirectPath.reason : CallStateMachine.connectFailedReason)
        case .disconnected:
            // Wi-Fi blips recover on their own; a link gone 8 s is lost.
            disconnectGrace?.cancel()
            disconnectGrace = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                guard let self, !Task.isCancelled, self.peer === peer else { return }
                self.service?.mediaFailed(Self.lostReason)
            }
        default:
            break
        }
    }
}

extension CallMedia: RTCPeerConnectionDelegate {
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    nonisolated func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}

    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        Task { @MainActor in self.iceChanged(newState, on: peerConnection) }
    }

    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        let c = NIPACIceCandidate(candidate: candidate.sdp, sdpMid: candidate.sdpMid, sdpMLineIndex: candidate.sdpMLineIndex)
        Task { @MainActor in
            guard self.peer === peerConnection else { return }
            self.service?.localCandidate(c)
        }
    }

    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didAdd rtpReceiver: RTCRtpReceiver, streams mediaStreams: [RTCMediaStream]) {
        guard let track = rtpReceiver.track as? RTCVideoTrack else { return }
        Task { @MainActor in
            guard self.peer === peerConnection else { return }
            self.remoteVideo = track
        }
    }
}
