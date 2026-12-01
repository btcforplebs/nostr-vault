package com.nostrvault.service.calls

/**
 * The NIP-AC call state machine (nips #2301 "Call State Machine"), two-person calls only. Pure: it
 * takes signals and taps and returns [CallEffect]s for [CallController] to carry out, so the whole
 * table (#2301 S1-S29, R1-R7, B1-B12) runs as plain JVM tests. Not thread-safe: the controller calls
 * it from one coroutine at a time.
 *
 * ```
 * idle ──initiate──▶ offering ──answer──▶ connecting ──onPeerConnected──▶ connected
 *  └──offer (followed)──▶ incoming ──accept──▶ connecting
 * every active state ──hangup/reject/timeout/failure──▶ ended ──2 s──▶ idle
 * ```
 *
 * Logen's rules (26ee9eed) that live here:
 * - The callee must follow the caller: an offer from anyone else is dropped with nothing sent.
 * - No candidate before Accept: our own candidates are held while offering and only go out once the
 *   other side has answered; a callee has no connection (so no candidates) until it accepts.
 * - No LAN candidate ever: every outgoing candidate and SDP passes [CandidatePolicy].
 * - Every way into [CallState.Ended] emits exactly one [CallEffect.Release].
 * - A failed connect ends with a reason ([EndReason.CONNECT_FAILED] + detail).
 *
 * Twin of Apple `CallStateMachine.swift` and web `src/net/calls/call-machine.js`.
 */
class CallStateMachine(
    private val self: String,
    private val settings: () -> CallSettings = { CallSettings() },
) {
    var state: CallState = CallState.Idle
        private set

    private val seen = object : LinkedHashMap<String, Unit>(256, 0.75f, false) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Unit>?) = size > MAX_SEEN
    }

    /** Our own candidates, held until the callee answers ("no candidate before Accept"). */
    private val heldLocal = mutableListOf<IceCandidate>()

    /** The peer's candidates that came before we could use them, per (sender, call-id) (#2301 B1-B12). */
    private val heldRemote = LinkedHashMap<Pair<String, String>, MutableList<Pair<Long, IceCandidate>>>()

    /** Calls that ended here: a re-sent offer for one never rings again (as Apple A2 / web W1). */
    private val endedCallIds = LinkedHashSet<String>()

    /** Who we already told "busy" for which call, so a repeated offer doesn't get a reply each time. */
    private val busyAnswered = LinkedHashSet<String>()

    // ── Signals from the other side ─────────────────────────────────────────

    /**
     * One unwrapped, signature-checked signal. [follows] is the active account's follow list, [blocked]
     * its blocked people; [nowS] is Unix seconds.
     */
    fun onSignal(sig: NipAcSignal, nowS: Long, follows: Set<String>, blocked: Set<String>): List<CallEffect> {
        if (seen.containsKey(sig.id)) return emptyList() // S13
        seen[sig.id] = Unit
        val stale = settings().staleSeconds
        if (kotlin.math.abs(nowS - sig.createdAt) > stale) return emptyList() // S12 (and as far into the future)
        if (sig.isGroup) return emptyList() // group calls are not joined in v1

        if (sig.sender == self) return onSelfSignal(sig)
        if (self !in sig.recipients) return emptyList()

        return when (sig.kind) {
            NipAcKind.OFFER -> onOffer(sig, follows, blocked)
            NipAcKind.ANSWER -> onAnswer(sig)
            NipAcKind.ICE -> onRemoteCandidate(sig, nowS)
            NipAcKind.HANGUP -> if (matches(sig) && state.isActive) end(EndReason.PEER_HANGUP, sig.content.ifBlank { null }) else emptyList()
            NipAcKind.REJECT -> {
                val s = state
                if (s is CallState.Offering && matches(sig)) {
                    end(if (sig.content.trim().equals("busy", true)) EndReason.PEER_BUSY else EndReason.PEER_REJECTED)
                } else {
                    emptyList()
                }
            }
            NipAcKind.RENEGOTIATE -> {
                val s = state
                if ((s is CallState.Connecting || s is CallState.Connected) && matches(sig)) {
                    listOf(CallEffect.Renegotiate(sig.content))
                } else {
                    emptyList()
                }
            }
        }
    }

    /** Answers and rejects from another of our devices end our ringing (S16); everything else of ours is an echo (S14, S15, S17). */
    private fun onSelfSignal(sig: NipAcSignal): List<CallEffect> {
        val s = state
        if (s !is CallState.Incoming || s.callId != sig.callId) return emptyList()
        return when (sig.kind) {
            NipAcKind.ANSWER -> end(EndReason.ANSWERED_ELSEWHERE)
            NipAcKind.REJECT -> end(EndReason.REJECTED_ELSEWHERE)
            else -> emptyList()
        }
    }

    private fun onOffer(sig: NipAcSignal, follows: Set<String>, blocked: Set<String>): List<CallEffect> {
        if (sig.sender in blocked || sig.sender !in follows) return emptyList() // S2: silent
        val type = sig.callType ?: return emptyList()
        if (sig.callId in endedCallIds) return emptyList() // a re-sent offer for a call that ended here
        val s = state
        if (s != CallState.Idle) {
            if (s.callId == sig.callId) return emptyList()
            val key = "${sig.sender}:${sig.callId}"
            if (!busyAnswered.add(key)) return emptyList()
            while (busyAnswered.size > MAX_BUSY) busyAnswered.remove(busyAnswered.first())
            return listOf(CallEffect.Send(NipAcKind.REJECT, sig.sender, sig.callId, "busy")) // S11
        }
        state = CallState.Incoming(sig.callId, sig.sender, type, sig.content, sig.fips)
        return listOf(
            CallEffect.StartRinging,
            CallEffect.StartTimer(CallTimer.RING, sig.callId, settings().ringSeconds * 1000L),
        )
    }

    private fun onAnswer(sig: NipAcSignal): List<CallEffect> {
        if (!matches(sig)) return emptyList() // S23
        return when (val s = state) {
            is CallState.Offering -> {
                state = CallState.Connecting(s.callId, s.peer, s.type, isCaller = true, peerFips = sig.fips)
                buildList {
                    add(CallEffect.StopRingback)
                    add(CallEffect.ApplyRemoteAnswer(sig.content))
                    heldLocal.forEach { add(sendCandidate(s, it)) }
                    heldLocal.clear()
                    drainRemote(s.peer, s.callId).forEach { add(CallEffect.AddRemoteCandidate(it)) }
                    add(CallEffect.StartTimer(CallTimer.CONNECT, s.callId, CallSettings.CONNECT_TIMEOUT_MS))
                }
            }
            // R5: the answer to our renegotiation.
            is CallState.Connecting, is CallState.Connected -> listOf(CallEffect.ApplyRemoteAnswer(sig.content))
            else -> emptyList()
        }
    }

    private fun onRemoteCandidate(sig: NipAcSignal, nowS: Long): List<CallEffect> {
        val c = NipAcEvent.parseCandidate(sig.content) ?: return emptyList()
        val s = state
        if ((s is CallState.Connecting || s is CallState.Connected) && matches(sig)) {
            return listOf(CallEffect.AddRemoteCandidate(c)) // S25, B6
        }
        // B1, B2, B5, B8, B9: hold until there is a connection with a remote description for this call.
        val key = sig.sender to sig.callId
        val list = heldRemote.getOrPut(key) { mutableListOf() }
        if (list.size < MAX_HELD_PER_CALL) list.add(nowS to c)
        while (heldRemote.size > MAX_HELD_CALLS) heldRemote.remove(heldRemote.keys.first())
        return emptyList()
    }

    // ── Taps and media events ───────────────────────────────────────────────

    /** S7: start a call. [offerSdp] is the local offer; it leaves with no candidates in it. */
    fun initiate(callId: String, peer: String, type: CallType, offerSdp: String): List<CallEffect> {
        if (state != CallState.Idle || peer == self) return emptyList()
        state = CallState.Offering(callId, peer, type)
        heldLocal.clear()
        return listOf(
            CallEffect.Send(NipAcKind.OFFER, peer, callId, CandidatePolicy.outgoingSdp(offerSdp), type),
            CallEffect.StartRingback,
            CallEffect.StartTimer(CallTimer.RING, callId, settings().ringSeconds * 1000L),
        )
    }

    /**
     * S3: the callee tapped Accept and the media side made [answerSdp] from the stored offer. Tells our
     * other devices too (multi-device "answered elsewhere").
     */
    fun accept(answerSdp: String): List<CallEffect> {
        val s = state as? CallState.Incoming ?: return emptyList()
        state = CallState.Connecting(s.callId, s.peer, s.type, isCaller = false, peerFips = s.peerFips)
        val sdp = CandidatePolicy.outgoingSdp(answerSdp)
        return buildList {
            add(CallEffect.StopRinging)
            // Signed once with the caller in `p`, wrapped to the caller and to us (our other devices stop ringing).
            add(CallEffect.Send(NipAcKind.ANSWER, s.peer, s.callId, sdp, alsoToSelf = true))
            drainRemote(s.peer, s.callId).forEach { add(CallEffect.AddRemoteCandidate(it)) } // B3, B4, B11
            add(CallEffect.StartTimer(CallTimer.CONNECT, s.callId, CallSettings.CONNECT_TIMEOUT_MS))
        }
    }

    /** S9: decline. Tells the caller and our other devices. */
    fun reject(): List<CallEffect> {
        val s = state as? CallState.Incoming ?: return emptyList()
        return listOf(CallEffect.Send(NipAcKind.REJECT, s.peer, s.callId, "", alsoToSelf = true)) + end(EndReason.REJECTED)
    }

    /** S18-S21: hang up from any state. While ringing it is a decline. */
    fun hangup(): List<CallEffect> = when (val s = state) {
        is CallState.Incoming -> reject()
        is CallState.Offering, is CallState.Connecting, is CallState.Connected ->
            listOf(CallEffect.Send(NipAcKind.HANGUP, s.peer!!, s.callId!!, "")) + end(EndReason.HANGUP)
        else -> emptyList()
    }

    /** A candidate our own connection found. Sent only after Accept, and only if [CandidatePolicy] lets it out. */
    fun onLocalCandidate(c: IceCandidate): List<CallEffect> {
        val ok = CandidatePolicy.outgoing(c) ?: return emptyList()
        return when (val s = state) {
            is CallState.Offering -> { if (heldLocal.size < MAX_HELD_PER_CALL) heldLocal.add(ok); emptyList() }
            is CallState.Connecting, is CallState.Connected -> listOf(sendCandidate(s, ok))
            else -> emptyList()
        }
    }

    /** S4: media is flowing. */
    fun onPeerConnected(): List<CallEffect> {
        val s = state as? CallState.Connecting ?: return emptyList()
        state = CallState.Connected(s.callId, s.peer, s.type, s.isCaller)
        return listOf(CallEffect.CancelTimer(CallTimer.CONNECT))
    }

    /** The connection could not be made, or was lost. Tells the other side why, then ends with [detail]. */
    fun onConnectFailed(detail: String): List<CallEffect> {
        val s = state
        val reason = when (s) {
            is CallState.Connecting -> EndReason.CONNECT_FAILED
            is CallState.Connected -> EndReason.CONNECTION_LOST
            is CallState.Offering, is CallState.Incoming -> EndReason.ERROR
            else -> return emptyList()
        }
        // While ringing (Accept failed) the caller is told with a reject, so it stops ringing at once.
        val kind = if (s is CallState.Incoming) NipAcKind.REJECT else NipAcKind.HANGUP
        val send = listOf(CallEffect.Send(kind, s.peer!!, s.callId!!, detail))
        return send + end(reason, detail)
    }

    /** Our renegotiation offer (video on/off). */
    fun renegotiate(offerSdp: String): List<CallEffect> {
        val s = state
        if (s !is CallState.Connecting && s !is CallState.Connected) return emptyList()
        return listOf(CallEffect.Send(NipAcKind.RENEGOTIATE, s.peer!!, s.callId!!, CandidatePolicy.outgoingSdp(offerSdp)))
    }

    /** R5: our answer to their renegotiation is a kind 25051. */
    fun renegotiationAnswer(answerSdp: String): List<CallEffect> {
        val s = state
        if (s !is CallState.Connecting && s !is CallState.Connected) return emptyList()
        return listOf(CallEffect.Send(NipAcKind.ANSWER, s.peer!!, s.callId!!, CandidatePolicy.outgoingSdp(answerSdp)))
    }

    fun onTimer(timer: CallTimer, callId: String): List<CallEffect> {
        val s = state
        if (s.callId != callId) return emptyList()
        return when (timer) {
            CallTimer.RING -> when (s) {
                is CallState.Offering -> listOf(CallEffect.Send(NipAcKind.HANGUP, s.peer, s.callId, "no answer")) + end(EndReason.NO_ANSWER)
                is CallState.Incoming -> end(EndReason.MISSED) // nothing is sent: they learn nothing
                else -> emptyList()
            }
            CallTimer.CONNECT ->
                if (s is CallState.Connecting) onConnectFailed(CONNECT_TIMEOUT_DETAIL) else emptyList()
            CallTimer.RESET -> if (s is CallState.Ended) { state = CallState.Idle; emptyList() } else emptyList() // S6
        }
    }

    /** S27: back to idle from anywhere, releasing an active call. */
    fun reset(): List<CallEffect> {
        val wasActive = state.isActive
        state = CallState.Idle
        heldLocal.clear()
        return if (wasActive) listOf(CallEffect.Release) else emptyList()
    }

    // ── Helpers ─────────────────────────────────────────────────────────────

    private fun matches(sig: NipAcSignal): Boolean = state.callId == sig.callId && state.peer == sig.sender

    private fun sendCandidate(s: CallState, c: IceCandidate) =
        CallEffect.Send(NipAcKind.ICE, s.peer!!, s.callId!!, NipAcEvent.candidateContent(c))

    private fun drainRemote(peer: String, callId: String): List<IceCandidate> =
        heldRemote.remove(peer to callId).orEmpty().map { it.second } // B10: other peers stay

    private fun end(reason: EndReason, detail: String? = null): List<CallEffect> {
        val s = state
        if (!s.isActive) return emptyList()
        state = CallState.Ended(s.callId!!, s.peer!!, s.type!!, reason, detail)
        endedCallIds.add(s.callId!!)
        while (endedCallIds.size > MAX_ENDED) endedCallIds.remove(endedCallIds.first())
        heldLocal.clear()
        heldRemote.remove(s.peer!! to s.callId!!)
        return listOf(
            CallEffect.Release,
            CallEffect.CancelTimer(CallTimer.RING),
            CallEffect.CancelTimer(CallTimer.CONNECT),
            CallEffect.StartTimer(CallTimer.RESET, s.callId!!, CallSettings.ENDED_SHOW_MS),
        )
    }

    companion object {
        const val MAX_SEEN = 2_000
        const val MAX_ENDED = 64
        const val MAX_HELD_PER_CALL = 64
        const val MAX_HELD_CALLS = 8
        const val MAX_BUSY = 64
        const val CONNECT_TIMEOUT_DETAIL = "Couldn't connect directly. Their network or yours blocks direct calls."
    }
}

sealed interface CallState {
    val callId: String? get() = null
    val peer: String? get() = null
    val type: CallType? get() = null
    val isActive: Boolean get() = false

    data object Idle : CallState

    data class Offering(override val callId: String, override val peer: String, override val type: CallType) : CallState {
        override val isActive get() = true
    }

    data class Incoming(
        override val callId: String,
        override val peer: String,
        override val type: CallType,
        val offerSdp: String,
        val peerFips: FipsCallTag? = null,
    ) : CallState {
        override val isActive get() = true
    }

    data class Connecting(
        override val callId: String,
        override val peer: String,
        override val type: CallType,
        val isCaller: Boolean,
        val peerFips: FipsCallTag? = null,
    ) : CallState {
        override val isActive get() = true
    }

    data class Connected(
        override val callId: String,
        override val peer: String,
        override val type: CallType,
        val isCaller: Boolean,
    ) : CallState {
        override val isActive get() = true
    }

    data class Ended(
        override val callId: String,
        override val peer: String,
        override val type: CallType,
        val reason: EndReason,
        /** Why, in words, when there is more to say (a failed connect). */
        val detail: String? = null,
    ) : CallState
}

enum class EndReason {
    HANGUP, PEER_HANGUP, REJECTED, PEER_REJECTED, PEER_BUSY, NO_ANSWER, MISSED,
    ANSWERED_ELSEWHERE, REJECTED_ELSEWHERE, CONNECT_FAILED, CONNECTION_LOST, ERROR,
}

enum class CallTimer { RING, CONNECT, RESET }

sealed interface CallEffect {
    /** Sign a NIP-AC event, wrap it in a kind 21059 for [to] (and us), publish to [to]'s (and our) DM relays. */
    data class Send(
        val kind: NipAcKind,
        val to: String,
        val callId: String,
        val content: String,
        val callType: CallType? = null,
        /** The same signed event is also wrapped to ourselves ("answered/rejected elsewhere"). */
        val alsoToSelf: Boolean = false,
    ) : CallEffect

    data object StartRinging : CallEffect
    data object StopRinging : CallEffect
    data object StartRingback : CallEffect
    data object StopRingback : CallEffect
    data class ApplyRemoteAnswer(val sdp: String) : CallEffect
    data class AddRemoteCandidate(val candidate: IceCandidate) : CallEffect
    data class Renegotiate(val offerSdp: String) : CallEffect
    data class StartTimer(val timer: CallTimer, val callId: String, val ms: Long) : CallEffect
    data class CancelTimer(val timer: CallTimer) : CallEffect

    /** Stop every track, close the connection, stop ringing, give the audio back, end the service. */
    data object Release : CallEffect
}
