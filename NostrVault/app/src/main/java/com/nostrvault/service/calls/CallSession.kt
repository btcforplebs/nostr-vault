package com.nostrvault.service.calls

import android.util.Log
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.util.UUID

/**
 * One account's calls: runs [CallStateMachine] and carries out its effects with the media side, the
 * alerts and the relays. One input at a time (a mutex); sends go out in order on their own queue so a
 * slow relay never holds up a hang-up. Built per account by [CallController].
 */
class CallSession(
    val self: String,
    private val scope: CoroutineScope,
    private val settings: () -> CallSettings,
    private val sender: suspend (CallEffect.Send, Boolean) -> Boolean,
    private val media: CallMediaPort,
    private val alerts: CallAlerts,
    private val follows: () -> Set<String>,
    private val blocked: () -> Set<String>,
    private val nowS: () -> Long = { System.currentTimeMillis() / 1000 },
    private val log: (String) -> Unit = { runCatching { Log.d(TAG, it) } },
) : CallMediaPort.Listener {
    private val machine = CallStateMachine(self, settings)
    private val mutex = Mutex()
    private val _state = MutableStateFlow<CallState>(CallState.Idle)
    val state: StateFlow<CallState> = _state.asStateFlow()
    private val timers = HashMap<CallTimer, Job>()
    private val outbox = Channel<Pair<CallEffect.Send, Boolean>>(Channel.UNLIMITED)
    @Volatile private var closed = false

    init {
        scope.launch {
            for ((send, user) in outbox) {
                // Candidates go out side by side; everything else in order (an answer before its candidates).
                if (send.kind == NipAcKind.ICE) {
                    scope.launch { runCatching { sender(send, user) } }
                    continue
                }
                val ok = runCatching { sender(send, user) }.getOrDefault(false)
                if (!ok && send.kind == NipAcKind.OFFER) {
                    input { if (it.state.callId == send.callId) it.onConnectFailed(NOT_SENT) else emptyList() }
                }
            }
        }
    }

    /** Starts a call. Null when it started, else why not. */
    suspend fun call(peer: String, type: CallType): String? = mutex.withLock {
        if (closed) return "Calls are off for this account."
        if (machine.state != CallState.Idle) return "You're already in a call."
        val callId = UUID.randomUUID().toString()
        media.listener = this
        val offer = try {
            media.createOffer(callId, peer, type)
        } catch (e: Exception) {
            media.release()
            return e.message ?: "Couldn't start the call."
        }
        apply(machine.initiate(callId, peer, type, offer), userInitiated = true)
        null
    }

    suspend fun accept() = input(userInitiated = true) { m ->
        val s = m.state as? CallState.Incoming ?: return@input emptyList()
        media.listener = this
        val answer = try {
            media.acceptOffer(s.callId, s.peer, s.type, s.offerSdp)
        } catch (e: Exception) {
            return@input m.onConnectFailed(e.message ?: "Couldn't answer the call.")
        }
        m.accept(answer)
    }

    suspend fun reject() = input(userInitiated = true) { it.reject() }
    suspend fun hangup() = input(userInitiated = true) { it.hangup() }

    suspend fun onSignal(sig: NipAcSignal) = input { it.onSignal(sig, nowS(), follows(), blocked()) }

    /** Account switched or signed out: hang up, release, and take no more input. */
    suspend fun close() {
        input(userInitiated = false) { it.hangup() + it.reset() }
        closed = true
        timers.values.forEach { it.cancel() }
        outbox.close()
    }

    override fun onLocalCandidate(candidate: IceCandidate) {
        log("local candidate ${candidate.candidate.substringAfter(" typ ").substringBefore(' ')}${if (CandidatePolicy.outgoing(candidate) == null) " (kept here)" else ""}")
        scope.launch { input { it.onLocalCandidate(candidate) } }
    }
    override fun onConnected() { scope.launch { input { it.onPeerConnected() } } }
    override fun onFailed(detail: String) { scope.launch { input { it.onConnectFailed(detail) } } }

    private suspend fun input(userInitiated: Boolean = false, block: suspend (CallStateMachine) -> List<CallEffect>) =
        mutex.withLock {
            if (closed) return@withLock
            apply(block(machine), userInitiated)
        }

    /** Runs [effects] in order. Must hold [mutex]. A media step that throws ends the call with its message. */
    private suspend fun apply(effects: List<CallEffect>, userInitiated: Boolean) {
        if (machine.state != _state.value) {
            log("state ${describe(machine.state)}")
            runCatching { alerts.onState(machine.state) }
        }
        _state.value = machine.state
        for (e in effects) {
            val more: List<CallEffect> = try {
                when (e) {
                    is CallEffect.Send -> { outbox.trySend(e to userInitiated); emptyList() }
                    CallEffect.StartRinging -> { (machine.state as? CallState.Incoming)?.let(alerts::startRinging); emptyList() }
                    CallEffect.StopRinging -> { alerts.stopRinging(); emptyList() }
                    CallEffect.StartRingback -> { alerts.startRingback(); emptyList() }
                    CallEffect.StopRingback -> { alerts.stopRingback(); emptyList() }
                    is CallEffect.ApplyRemoteAnswer -> { media.applyAnswer(e.sdp); emptyList() }
                    is CallEffect.AddRemoteCandidate -> {
                        log("remote candidate ${e.candidate.candidate.substringAfter(" typ ").substringBefore(' ')}")
                        media.addRemoteCandidate(e.candidate); emptyList()
                    }
                    is CallEffect.Renegotiate -> machine.renegotiationAnswer(media.answerRenegotiation(e.offerSdp))
                    is CallEffect.StartTimer -> { startTimer(e); emptyList() }
                    is CallEffect.CancelTimer -> { timers.remove(e.timer)?.cancel(); emptyList() }
                    CallEffect.Release -> { release(); emptyList() }
                }
            } catch (ex: kotlinx.coroutines.CancellationException) {
                throw ex
            } catch (ex: Exception) {
                log("call step ${e::class.simpleName} failed: ${ex.message}")
                machine.onConnectFailed(ex.message ?: "Call failed.")
            }
            if (more.isNotEmpty()) apply(more, userInitiated)
        }
        if (machine.state != _state.value) {
            log("state ${describe(machine.state)}")
            runCatching { alerts.onState(machine.state) }
        }
        _state.value = machine.state
    }

    /** The one release every end runs (Logen: "every end runs release()"). */
    private fun release() {
        log("release ${machine.state.callId?.take(8)}")
        runCatching { media.release() }
        runCatching { alerts.release() }
        if (media.listener === this) media.listener = null
    }

    private fun describe(s: CallState): String = when (s) {
        is CallState.Ended -> "Ended(${s.reason}${s.detail?.let { ": $it" } ?: ""}) ${s.callId.take(8)}"
        else -> "${s::class.simpleName} ${s.callId?.take(8) ?: ""}"
    }

    private fun startTimer(t: CallEffect.StartTimer) {
        timers.remove(t.timer)?.cancel()
        timers[t.timer] = scope.launch {
            delay(t.ms)
            // Its own coroutine: the timer's end may cancel this job (CancelTimer), and must not cancel itself mid-step.
            scope.launch { input { it.onTimer(t.timer, t.callId) } }
        }
    }

    companion object {
        private const val TAG = "Calls"
        const val NOT_SENT = "Couldn't send the call to their relays."
    }
}
