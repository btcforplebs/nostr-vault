package com.nostrvault.service.groups

import com.nostrvault.data.model.groups.GroupFrames
import com.nostrvault.data.model.groups.GroupWireEvent
import com.nostrvault.data.remote.RelayConnection
import com.nostrvault.data.remote.WebSocketClient
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/**
 * One connection to one group relay, shared by every group on it. Opened at
 * launch (not when a screen opens), it keeps each group's REQs and sends them
 * again on every reconnect; the [WebSocketClient] under it redials by itself
 * with backoff. NIP-42 is the shared RelayAuthResponder (`answersAuth`): REQs
 * go out at once, and a relay that refuses one with `auth-required:` gets it
 * again after sign-in. No fixed timer.
 *
 * Every method is called on [scope]'s thread (main); frames are parsed and
 * signature-checked on [parse], then handed back on [scope] via [onFrames],
 * as many as are queued per hop.
 * Apple twin: Services/Groups/GroupSocket.swift.
 */
class GroupSocket(
    val url: String,
    private val scope: CoroutineScope,
    /** [scope]'s own (main) dispatcher: frames come back on it. */
    private val main: CoroutineDispatcher,
    private val parse: CoroutineDispatcher,
    private val connect: (String) -> RelayConnection,
    private val verify: (String) -> Boolean,
    /** How long a frame waits for others to share its Main hop; 0 in tests. */
    private val batchWindowMs: Long = 0,
) {
    sealed class Frame {
        data class Event(val event: GroupWireEvent, val subscription: String) : Frame()
        data class Eose(val subscription: String) : Frame()
        data class Answer(val answer: GroupFrames.Answer) : Frame()
    }

    /** Frames in arrival order, several per call when they came in faster than Main took them. */
    var onFrames: ((List<Frame>) -> Unit)? = null
    var onState: ((WebSocketClient.ConnectionState) -> Unit)? = null

    private var conn: RelayConnection? = null
    private val jobs = mutableListOf<Job>()
    /** Subscription id → its REQ frame, sent again on every (re)connect. */
    private val subscriptions = LinkedHashMap<String, String>()
    /** EVENT frames written while the socket was not open; sent on connect. */
    private val outbox = mutableListOf<String>()
    private var closed = false
    /** This connection's REQs went out again after its sign-in was accepted. */
    private var resentAfterSignIn = false

    val isConnected: Boolean get() = conn?.connectionState?.value == WebSocketClient.ConnectionState.CONNECTED
    val hasSubscriptions: Boolean get() = subscriptions.isNotEmpty()

    /** Dials now if the socket is down, cutting short a backoff wait (back in front, or the user acted). */
    fun open() {
        closed = false
        val c = conn
        if (c == null) dial()
        else if (c.connectionState.value == WebSocketClient.ConnectionState.DISCONNECTED) c.connect()
    }

    fun close() {
        closed = true
        jobs.forEach { it.cancel() }
        jobs.clear()
        conn?.disconnect()
        conn = null
        outbox.clear()
    }

    /** Keeps [filters] open under [id], now and after every reconnect. */
    fun subscribe(id: String, filters: List<JsonObject>) {
        val frame = JsonArray(listOf(JsonPrimitive("REQ"), JsonPrimitive(id)) + filters).toString()
        subscriptions[id] = frame
        if (isConnected) conn?.send(frame)
    }

    fun unsubscribe(id: String) {
        if (subscriptions.remove(id) == null) return
        if (isConnected) conn?.send(JsonArray(listOf(JsonPrimitive("CLOSE"), JsonPrimitive(id))).toString())
    }

    /**
     * Sends an EVENT frame now, or when the socket opens. False when the socket
     * is closed for good (the caller fails the send at once).
     */
    fun publish(frame: String): Boolean {
        if (closed) return false
        if (isConnected && conn?.send(frame) == true) return true
        outbox += frame
        open()
        return true
    }

    /**
     * Takes back event [id], whose send, join or leave has failed: out of the
     * outbox (not sent yet) and out of the sign-in resend list (refused with
     * `auth-required:`), so it can't go out later behind the user's back.
     */
    fun withdraw(frame: String, id: String) {
        outbox.remove(frame)
        conn?.forgetAuthRetry(id)
    }

    /** The relay refused [id] with `auth-required:` and this socket is signing in to send it again. */
    fun awaitsAuthRetry(id: String): Boolean = conn?.awaitsAuthRetry(id) ?: false

    private fun dial() {
        jobs.forEach { it.cancel() }
        jobs.clear()
        // Never two live sockets to one relay: the old one goes first.
        conn?.disconnect()
        val c = connect(url)
        conn = c
        resentAfterSignIn = false
        // Parsed off Main into a queue; Main takes everything queued in one
        // hop. A group's history comes as hundreds of frames, and one Main
        // message per frame held Main for 1-4 s on a cold open (2026-12-11).
        val frames = Channel<Frame>(Channel.UNLIMITED)
        jobs += scope.launch(parse) {
            c.messages.collect { text -> parseFrame(text)?.let { frames.trySend(it) } }
        }
        jobs += scope.launch(parse) {
            for (first in frames) {
                // Frames that come within the window share a hop (a history arrives as a burst).
                if (batchWindowMs > 0) delay(batchWindowMs)
                val batch = ArrayList<Frame>().apply { add(first) }
                while (batch.size < MAX_BATCH) batch += frames.tryReceive().getOrNull() ?: break
                withContext(main) {
                    if (conn !== c) return@withContext
                    batch.forEach { resendAfterSignIn(c, it) }
                    onFrames?.invoke(batch)
                }
            }
        }
        jobs += scope.launch {
            c.connectionState.collect { state ->
                if (conn !== c) return@collect
                onState?.invoke(state)
                if (state == WebSocketClient.ConnectionState.CONNECTED) connected(c)
            }
        }
        c.connect()
    }

    private fun connected(c: RelayConnection) {
        resentAfterSignIn = false
        subscriptions.values.forEach { c.send(it) }
        val waiting = outbox.toList()
        outbox.clear()
        for (frame in waiting) if (!c.send(frame)) outbox += frame
    }

    /**
     * A relay may answer a REQ made before sign-in with less, and no CLOSED:
     * relay29 and pyramid leave a private group's admins and members out for a
     * reader they don't know yet. So once the relay accepts this connection's
     * AUTH, every REQ goes out again, once (same ids, so each replaces itself;
     * the timeline drops repeats).
     */
    private fun resendAfterSignIn(c: RelayConnection, frame: Frame) {
        if (resentAfterSignIn) return
        val ok = (frame as? Frame.Answer)?.answer as? GroupFrames.Answer.Ok ?: return
        if (!ok.accepted || !c.relayAuthAccepted) return
        resentAfterSignIn = true
        subscriptions.values.forEach { c.send(it) }
    }

    /** EVENT (signature checked), EOSE, OK and CLOSED; anything else is null. */
    private fun parseFrame(text: String): Frame? {
        if (!text.startsWith("[\"EVENT\"") && !text.startsWith("[\"EOSE\"") &&
            !text.startsWith("[\"OK\"") && !text.startsWith("[\"CLOSED\"")
        ) return null
        val array = runCatching { Json.parseToJsonElement(text) as? JsonArray }.getOrNull() ?: return null
        fun str(i: Int) = (array.getOrNull(i) as? JsonPrimitive)?.takeIf { it.isString }?.content
        return when (str(0)) {
            "EVENT" -> {
                val sub = str(1) ?: return null
                val obj = array.getOrNull(2) as? JsonObject ?: return null
                val event = GroupWireEvent.fromJson(obj) ?: return null
                if (!verify(obj.toString())) return null
                Frame.Event(event, sub)
            }
            "EOSE" -> Frame.Eose(str(1) ?: return null)
            else -> GroupFrames.answer(array)?.let { Frame.Answer(it) }
        }
    }

    private companion object {
        /** At most this many frames per Main hop, so one hop stays short. */
        const val MAX_BATCH = 300
    }
}
