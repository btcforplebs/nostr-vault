package com.nostrvault.service.calls

import android.Manifest
import android.content.Context
import android.util.Log
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import org.webrtc.AudioSource
import org.webrtc.AudioTrack
import org.webrtc.Camera2Enumerator
import org.webrtc.CameraVideoCapturer
import org.webrtc.DataChannel
import org.webrtc.EglBase
import org.webrtc.MediaConstraints
import org.webrtc.MediaStream
import org.webrtc.MediaStreamTrack
import org.webrtc.PeerConnection
import org.webrtc.RtpReceiver
import org.webrtc.RtpTransceiver
import org.webrtc.SdpObserver
import org.webrtc.SessionDescription
import org.webrtc.SurfaceTextureHelper
import org.webrtc.VideoSource
import org.webrtc.VideoTrack
import javax.inject.Inject
import javax.inject.Singleton
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/**
 * A call's media over WebRTC (D3), STUN-only: the peer connection has public STUN servers and no TURN
 * entry at all, so media goes straight between the two phones or the call fails with a reason. Every
 * candidate it finds goes through [CallStateMachine] / [CandidatePolicy] before anything leaves.
 *
 * The FIPS path ([CallPath]) stays switched off until the engine's call grants and UDP door land
 * (fips F1 + F2); until then every call, NV or not, uses this path.
 *
 * Twin of Apple `CallMedia.swift` and web `src/net/calls/rtc.js`.
 */
@Singleton
class CallMedia @Inject constructor(
    @ApplicationContext private val context: Context,
    private val factory: WebRtcFactory,
    private val settingsStore: CallSettingsStore,
) : CallMediaPort {
    override var listener: CallMediaPort.Listener? = null

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val audio = CallAudio(context)
    private var pc: PeerConnection? = null
    private var audioSource: AudioSource? = null
    private var audioTrack: AudioTrack? = null
    private var videoSource: VideoSource? = null
    private var videoTrack: VideoTrack? = null
    private var capturer: CameraVideoCapturer? = null
    private var cameraHelper: SurfaceTextureHelper? = null
    private var lostJob: Job? = null

    private val _localVideo = MutableStateFlow<VideoTrack?>(null)
    private val _remoteVideo = MutableStateFlow<VideoTrack?>(null)
    private val _micMuted = MutableStateFlow(false)
    private val _speakerOn = MutableStateFlow(false)
    private val _cameraOff = MutableStateFlow(false)

    /** Our camera, for the small preview (video calls). */
    val localVideo: StateFlow<VideoTrack?> = _localVideo.asStateFlow()
    /** Their video, once it arrives. */
    val remoteVideo: StateFlow<VideoTrack?> = _remoteVideo.asStateFlow()
    val micMuted: StateFlow<Boolean> = _micMuted.asStateFlow()
    val speakerOn: StateFlow<Boolean> = _speakerOn.asStateFlow()
    val cameraOff: StateFlow<Boolean> = _cameraOff.asStateFlow()
    val eglContext: EglBase.Context get() = factory.eglContext

    override suspend fun createOffer(callId: String, peer: String, type: CallType): String {
        val pc = build(type)
        val offer = pc.create(offer = true)
        pc.setLocal(offer)
        return offer.description
    }

    override suspend fun acceptOffer(callId: String, peer: String, type: CallType, offerSdp: String): String {
        val pc = build(type)
        pc.setRemote(SessionDescription(SessionDescription.Type.OFFER, offerSdp))
        val answer = pc.create(offer = false)
        pc.setLocal(answer)
        return answer.description
    }

    override suspend fun applyAnswer(sdp: String) {
        val pc = pc ?: throw IllegalStateException(ENDED)
        pc.setRemote(SessionDescription(SessionDescription.Type.ANSWER, sdp))
    }

    override suspend fun addRemoteCandidate(candidate: IceCandidate) {
        val pc = pc ?: return
        val ok = pc.addIceCandidate(org.webrtc.IceCandidate(candidate.sdpMid ?: "0", candidate.sdpMLineIndex, candidate.candidate))
        if (!ok) Log.d(TAG, "a remote candidate was not taken")
    }

    override suspend fun answerRenegotiation(offerSdp: String): String {
        val pc = pc ?: throw IllegalStateException(ENDED)
        pc.setRemote(SessionDescription(SessionDescription.Type.OFFER, offerSdp))
        val answer = pc.create(offer = false)
        pc.setLocal(answer)
        return answer.description
    }

    fun setMicMuted(muted: Boolean) {
        audioTrack?.setEnabled(!muted)
        _micMuted.value = muted
    }

    fun setSpeaker(on: Boolean) {
        audio.setSpeaker(on)
        _speakerOn.value = on
    }

    fun setCameraOff(off: Boolean) {
        videoTrack?.setEnabled(!off)
        _cameraOff.value = off
    }

    fun switchCamera() {
        runCatching { capturer?.switchCamera(null) }
    }

    @Synchronized
    override fun release() {
        lostJob?.cancel()
        lostJob = null
        val hadCall = pc != null || audioTrack != null
        runCatching { capturer?.stopCapture() }
        runCatching { capturer?.dispose() }
        capturer = null
        runCatching { pc?.dispose() } // closes it and drops its senders and receivers
        pc = null
        runCatching { videoTrack?.dispose() }
        runCatching { audioTrack?.dispose() }
        runCatching { videoSource?.dispose() }
        runCatching { audioSource?.dispose() }
        runCatching { cameraHelper?.dispose() }
        videoTrack = null; audioTrack = null; videoSource = null; audioSource = null; cameraHelper = null
        _localVideo.value = null
        _remoteVideo.value = null
        _micMuted.value = false
        _cameraOff.value = false
        _speakerOn.value = false
        audio.restore()
        if (hadCall) Log.d(TAG, "media released: no track live, mic and camera closed")
    }

    /** True while anything of a call is still holding the microphone, camera or connection (tests, checks). */
    val isLive: Boolean @Synchronized get() = pc != null || audioTrack != null || capturer != null

    @Synchronized
    private fun build(type: CallType): PeerConnection {
        if (pc != null) throw IllegalStateException("You're already in a call.")
        if (!CallService.has(context, Manifest.permission.RECORD_AUDIO)) throw IllegalStateException(CallPermissions.NO_MIC)
        val path = CallPath.pick(settingsStore.settings.value)
        val f = factory.get(allowLoopback = path == CallPath.Path.FIPS)
        val config = PeerConnection.RTCConfiguration(
            STUN_SERVERS.map { PeerConnection.IceServer.builder(it).createIceServer() },
        ).apply {
            sdpSemantics = PeerConnection.SdpSemantics.UNIFIED_PLAN
            continualGatheringPolicy = PeerConnection.ContinualGatheringPolicy.GATHER_CONTINUALLY
            tcpCandidatePolicy = PeerConnection.TcpCandidatePolicy.DISABLED
            bundlePolicy = PeerConnection.BundlePolicy.MAXBUNDLE
            rtcpMuxPolicy = PeerConnection.RtcpMuxPolicy.REQUIRE
            iceTransportsType = PeerConnection.IceTransportsType.ALL
        }
        val pc = f.createPeerConnection(config, observer) ?: throw IllegalStateException("Couldn't start the call.")
        this.pc = pc
        try {
            val aSource = f.createAudioSource(MediaConstraints()).also { audioSource = it }
            val aTrack = f.createAudioTrack("nv-audio", aSource).also { audioTrack = it }
            pc.addTrack(aTrack, listOf(STREAM))
            if (type == CallType.VIDEO) addCamera(f, pc)
            audio.start(video = type == CallType.VIDEO)
            _speakerOn.value = type == CallType.VIDEO
        } catch (e: Exception) {
            release()
            throw IllegalStateException(e.message ?: "Couldn't start the call.")
        }
        Log.d(TAG, "peer connection up (${path.name}, ${type.tag}, ${STUN_SERVERS.size} STUN, no TURN)")
        return pc
    }

    /** The front camera when allowed; without it the call still receives their video. */
    private fun addCamera(f: org.webrtc.PeerConnectionFactory, pc: PeerConnection) {
        val enumerator = Camera2Enumerator(context)
        val name = enumerator.deviceNames.firstOrNull { enumerator.isFrontFacing(it) } ?: enumerator.deviceNames.firstOrNull()
        if (!CallService.has(context, Manifest.permission.CAMERA) || name == null) {
            pc.addTransceiver(
                MediaStreamTrack.MediaType.MEDIA_TYPE_VIDEO,
                RtpTransceiver.RtpTransceiverInit(RtpTransceiver.RtpTransceiverDirection.RECV_ONLY),
            )
            _cameraOff.value = true
            return
        }
        val cap = enumerator.createCapturer(name, null)
        val helper = SurfaceTextureHelper.create("nv-camera", factory.eglContext)
        val source = f.createVideoSource(false)
        cap.initialize(helper, context, source.capturerObserver)
        cap.startCapture(VIDEO_W, VIDEO_H, VIDEO_FPS)
        val track = f.createVideoTrack("nv-video", source)
        pc.addTrack(track, listOf(STREAM))
        capturer = cap; cameraHelper = helper; videoSource = source; videoTrack = track
        _localVideo.value = track
    }

    private val observer = object : PeerConnection.Observer {
        override fun onIceCandidate(c: org.webrtc.IceCandidate) {
            listener?.onLocalCandidate(IceCandidate(c.sdp, c.sdpMid, c.sdpMLineIndex))
        }

        override fun onIceConnectionChange(state: PeerConnection.IceConnectionState) {
            Log.d(TAG, "ICE $state")
            when (state) {
                PeerConnection.IceConnectionState.CONNECTED, PeerConnection.IceConnectionState.COMPLETED -> {
                    lostJob?.cancel()
                    listener?.onConnected()
                }
                PeerConnection.IceConnectionState.FAILED -> listener?.onFailed(CallStateMachine.CONNECT_TIMEOUT_DETAIL)
                PeerConnection.IceConnectionState.DISCONNECTED -> {
                    // Often a blip (Wi-Fi to cellular); give it a moment before calling it lost.
                    lostJob?.cancel()
                    lostJob = scope.launch {
                        delay(LOST_AFTER_MS)
                        listener?.onFailed(CONNECTION_LOST)
                    }
                }
                else -> Unit
            }
        }

        override fun onTrack(transceiver: RtpTransceiver) {
            (transceiver.receiver.track() as? VideoTrack)?.let { _remoteVideo.value = it }
        }

        override fun onSignalingChange(state: PeerConnection.SignalingState) {}
        override fun onIceConnectionReceivingChange(receiving: Boolean) {}
        override fun onIceGatheringChange(state: PeerConnection.IceGatheringState) {}
        override fun onIceCandidatesRemoved(candidates: Array<out org.webrtc.IceCandidate>) {}
        override fun onAddStream(stream: MediaStream) {}
        override fun onRemoveStream(stream: MediaStream) {}
        override fun onDataChannel(channel: DataChannel) {}
        override fun onRenegotiationNeeded() {}
        override fun onAddTrack(receiver: RtpReceiver, streams: Array<out MediaStream>) {}
    }

    private suspend fun PeerConnection.create(offer: Boolean): SessionDescription = suspendCancellableCoroutine { c ->
        val o = object : SdpObserver {
            override fun onCreateSuccess(d: SessionDescription) { if (c.isActive) c.resume(d) }
            override fun onCreateFailure(e: String?) { if (c.isActive) c.resumeWithException(IllegalStateException("Couldn't set up the call: $e")) }
            override fun onSetSuccess() {}
            override fun onSetFailure(e: String?) {}
        }
        if (offer) createOffer(o, MediaConstraints()) else createAnswer(o, MediaConstraints())
    }

    private suspend fun PeerConnection.setLocal(d: SessionDescription) = set(d, local = true)
    private suspend fun PeerConnection.setRemote(d: SessionDescription) = set(d, local = false)

    private suspend fun PeerConnection.set(d: SessionDescription, local: Boolean): Unit = suspendCancellableCoroutine { c ->
        val o = object : SdpObserver {
            override fun onSetSuccess() { if (c.isActive) c.resume(Unit) }
            override fun onSetFailure(e: String?) { if (c.isActive) c.resumeWithException(IllegalStateException("Couldn't set up the call: $e")) }
            override fun onCreateSuccess(d: SessionDescription) {}
            override fun onCreateFailure(e: String?) {}
        }
        if (local) setLocalDescription(o, d) else setRemoteDescription(o, d)
    }

    companion object {
        private const val TAG = "Calls"
        private const val STREAM = "nv-call"
        private const val ENDED = "The call has ended."
        const val CONNECTION_LOST = "Connection lost."
        private const val LOST_AFTER_MS = 8_000L
        private const val VIDEO_W = 1280
        private const val VIDEO_H = 720
        private const val VIDEO_FPS = 30

        /** Public STUN only: they see this phone's public address, nothing else, and carry no media. No TURN, ever. */
        val STUN_SERVERS = listOf("stun:stun.l.google.com:19302", "stun:stun.cloudflare.com:3478")
    }
}

/**
 * Which way a call's media goes (plan §3 "Mixing"). The FIPS path (device-key punch through the mesh
 * engine) needs the engine's call grants + UDP door (fips F1 + F2) and stays off until they land
 * ([CallSettings.fipsPathEnabled] is false); every call uses STUN-only WebRTC until then.
 */
object CallPath {
    enum class Path { STUN, FIPS }

    fun pick(settings: CallSettings, peerOffersFips: Boolean = false): Path =
        if (settings.fipsPathEnabled && peerOffersFips) Path.FIPS else Path.STUN
}
