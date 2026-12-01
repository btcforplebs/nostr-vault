package com.nostrvault.service.calls

/**
 * What [CallController] needs from the media side (WebRTC, D3): make and take SDP, trade candidates,
 * and release everything. Kept free of WebRTC types so the controller and its tests stay plain JVM.
 * Every method may throw; the controller ends the call with the message.
 */
interface CallMediaPort {
    interface Listener {
        /** A candidate our connection found; [CallStateMachine] decides whether and when it leaves. */
        fun onLocalCandidate(candidate: IceCandidate)
        fun onConnected()
        /** The connection failed or was lost, with a reason the person can read. */
        fun onFailed(detail: String)
    }

    var listener: Listener?

    /** A local offer for a new call. Candidates are gathered but not put in it. */
    suspend fun createOffer(callId: String, peer: String, type: CallType): String

    /** Takes the caller's offer and returns our answer (only after Accept). */
    suspend fun acceptOffer(callId: String, peer: String, type: CallType, offerSdp: String): String

    suspend fun applyAnswer(sdp: String)
    suspend fun addRemoteCandidate(candidate: IceCandidate)

    /** Their renegotiation offer; returns our answer. */
    suspend fun answerRenegotiation(offerSdp: String): String

    /** Stop every track, close the connection, give the audio back. Safe to call twice. */
    fun release()

    /** Until the media side is built (D3): every call fails at once with a reason. */
    object None : CallMediaPort {
        override var listener: Listener? = null
        private fun no(): Nothing = throw IllegalStateException("Calls aren't available in this build yet.")
        override suspend fun createOffer(callId: String, peer: String, type: CallType): String = no()
        override suspend fun acceptOffer(callId: String, peer: String, type: CallType, offerSdp: String): String = no()
        override suspend fun applyAnswer(sdp: String) = no()
        override suspend fun addRemoteCandidate(candidate: IceCandidate) = no()
        override suspend fun answerRenegotiation(offerSdp: String): String = no()
        override fun release() {}
    }
}

/** Ringing, ringback and the foreground service (D1/D4). */
interface CallAlerts {
    fun startRinging(state: CallState.Incoming) {}
    fun stopRinging() {}
    fun startRingback() {}
    fun stopRingback() {}
    /** Every state the call passes through, so the foreground service can follow it. */
    fun onState(state: CallState) {}
    /** Part of every release: stop all sound and vibration, end the call's foreground service. */
    fun release() {}

    object None : CallAlerts
}
