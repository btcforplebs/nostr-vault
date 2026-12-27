package com.nostrvault.service

import com.nostrvault.data.remote.RelayConnection
import com.nostrvault.data.remote.WebSocketClient
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import java.util.concurrent.ConcurrentHashMap

/**
 * Reads pages of messages from one relay over one connection. A page either
 * ends with the relay's own EOSE or counts as not answered: silence, a refusal
 * and a dropped line are never taken for "nothing there".
 *
 * The caller collects [client]'s messages into [receive]; sign-in frames go on
 * to [onAuthFrame], and a page waits while the relay is letting us in.
 */
internal class DMRelayReader(
    private val client: RelayConnection,
    private val auth: DMReadAuthLink,
    private val quietMs: Long = QUIET_MS,
    private val onAuthFrame: (JsonArray) -> Unit,
) {
    private sealed class Frame {
        class Event(val json: JsonObject) : Frame()
        data object End : Frame()
        data object Refused : Frame()
    }

    private val open = ConcurrentHashMap<String, Channel<Frame>>()
    private val nextId = java.util.concurrent.atomic.AtomicInteger()
    private val prefix = "dm-ext-" + java.util.UUID.randomUUID().toString().take(8)

    suspend fun connect(): Boolean {
        client.connect()
        return withTimeoutOrNull(CONNECT_MS) {
            client.connectionState.first { it == WebSocketClient.ConnectionState.CONNECTED }
        } != null
    }

    fun receive(text: String) {
        val frame = runCatching { Json.parseToJsonElement(text) as? JsonArray }.getOrNull() ?: return
        fun str(i: Int) = (frame.getOrNull(i) as? JsonPrimitive)?.content
        when (str(0)) {
            "EVENT" -> (frame.getOrNull(2) as? JsonObject)?.let { open[str(1)]?.trySend(Frame.Event(it)) }
            "EOSE" -> open[str(1)]?.trySend(Frame.End)
            else -> {
                onAuthFrame(frame)
                // A refusal being answered with a sign-in isn't the end: the REQ goes again once the
                // relay lets us in. Nor is one that came before the relay's challenge.
                if (str(0) == "CLOSED" && !auth.isAuthenticating && !auth.isAwaitingChallenge && !auth.resentRecently) {
                    open[str(1)]?.trySend(Frame.Refused)
                }
            }
        }
    }

    /** One page's events, or null when the relay didn't answer it to the end. */
    suspend fun page(filter: String): List<JsonObject>? {
        if (client.connectionState.value != WebSocketClient.ConnectionState.CONNECTED) return null
        val id = "$prefix-${nextId.incrementAndGet()}"
        val frames = Channel<Frame>(Channel.UNLIMITED)
        open[id] = frames
        try {
            val req = "[\"REQ\",\"$id\",$filter]"
            auth.sent(id, req)
            if (!client.send(req)) return null
            val events = ArrayList<JsonObject>()
            var signingMs = 0L
            while (true) {
                when (val f = withTimeoutOrNull(quietMs) { frames.receive() }) {
                    is Frame.Event -> events += f.json
                    Frame.End -> return events
                    Frame.Refused -> return null
                    null -> {
                        // More time while signing in; after a "Sign in now" tap the signer's own screen may be open.
                        signingMs += quietMs
                        if (auth.mayExtend() || (auth.tapped && auth.isAuthenticating && signingMs < TAP_MS)) continue
                        return null
                    }
                }
            }
        } finally {
            open.remove(id)
            client.send("[\"CLOSE\",\"$id\"]")
        }
    }

    companion object {
        const val CONNECT_MS = 10_000L
        /** A relay silent this long in the middle of a page has not answered it. */
        const val QUIET_MS = 12_000L
        const val TAP_MS = 90_000L
    }
}
