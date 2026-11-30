package com.nostrvault.service

import com.nostrvault.data.remote.WebSocketClient
import com.nostrvault.relay.RelayStatusBook
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonPrimitive

/**
 * The app's one [RelayStatusBook] (Relays page plan D-O8): every relay socket
 * reports here (open, close, failure, NOTICE, CLOSED and OK-false reasons, AUTH
 * challenges), the DM read reports its sign-in results, and the feed's
 * [FeedService.relayStates] is mirrored in. The Relays page (D-O10) watches
 * [statuses]. Memory only, for this app run.
 */
object RelayStatusRecorder {
    private val lock = Any()
    private var book = RelayStatusBook()
    private val _statuses = MutableStateFlow<Map<String, RelayStatusBook.RelayStatus>>(emptyMap())

    /** Keyed by [RelayStatusBook.key]. */
    val statuses: StateFlow<Map<String, RelayStatusBook.RelayStatus>> = _statuses.asStateFlow()

    fun status(url: String): RelayStatusBook.RelayStatus? = statuses.value[RelayStatusBook.key(url)]

    private inline fun record(change: RelayStatusBook.() -> Unit) {
        synchronized(lock) {
            book.change()
            _statuses.value = book.snapshot()
        }
    }

    fun dialing(url: String) = record { dialing(url) }
    fun dialDropped(url: String) = record { dialDropped(url) }
    fun opened(url: String, handshakeMs: Long?) = record { opened(url, handshakeMs) }
    fun closed(url: String, why: String?) = record { closed(url, why) }
    fun failed(url: String, why: String) = record { failed(url, why) }
    fun signedIn(url: String) = record { signedIn(url) }
    fun signInRefused(url: String, why: String) = record { signInRefused(url, why) }

    /** A DM read's NIP-42 step ([DMReadAuth]): asked, signed in or given up. */
    fun dmReadAuth(url: String, step: DMReadAuth.Step) {
        when (step) {
            DMReadAuth.Step.None -> Unit
            is DMReadAuth.Step.Sign, is DMReadAuth.Step.Ask -> record { signInAsked(url) }
            is DMReadAuth.Step.Resend -> signedIn(url)
            is DMReadAuth.Step.GiveUp -> signInRefused(url, step.why)
        }
    }

    /**
     * Any frame a relay sent: NOTICE, CLOSED with words, OK false and AUTH go
     * in the book; everything else costs one prefix check.
     */
    fun frame(url: String, text: String) {
        val type = frameType(text) ?: return
        val array = runCatching { Json.parseToJsonElement(text) as? JsonArray }.getOrNull() ?: return
        fun at(i: Int) = (array.getOrNull(i) as? JsonPrimitive)?.content
        when (type) {
            "NOTICE" -> record { notice(url, at(1) ?: "") }
            "CLOSED" -> {
                val reason = at(2) ?: ""
                if (reason.isNotBlank()) record { subscriptionClosed(url, reason) }
            }
            "OK" -> if (at(2) == "false") record { postRefused(url, at(3) ?: "") }
            "AUTH" -> record { signInAsked(url) }
        }
    }

    /** Type of a frame worth recording, read from its first bytes; null for EVENT, EOSE and the rest. */
    internal fun frameType(text: String): String? {
        val start = text.indexOf('"')
        if (start < 0 || start > 4) return null
        return LOGGED_TYPES.firstOrNull { text.startsWith(it, start + 1) && text.startsWith("\"", start + 1 + it.length) }
    }

    private val LOGGED_TYPES = listOf("NOTICE", "CLOSED", "OK", "AUTH")

    private var feedJob: Job? = null

    /** Mirrors the feed's own per-relay socket state into the book. */
    fun followFeed(states: StateFlow<Map<String, WebSocketClient.ConnectionState>>, scope: CoroutineScope) {
        synchronized(lock) {
            feedJob?.cancel()
            feedJob = scope.launch(Dispatchers.Default) {
                states.collect { map -> record { feedStates(map.mapValues { feedLink(it.value) }) } }
            }
        }
    }

    internal fun feedLink(state: WebSocketClient.ConnectionState): RelayStatusBook.FeedLink = when (state) {
        WebSocketClient.ConnectionState.CONNECTING -> RelayStatusBook.FeedLink.CONNECTING
        WebSocketClient.ConnectionState.CONNECTED -> RelayStatusBook.FeedLink.CONNECTED
        WebSocketClient.ConnectionState.RECONNECTING -> RelayStatusBook.FeedLink.RECONNECTING
        WebSocketClient.ConnectionState.DISCONNECTED -> RelayStatusBook.FeedLink.DISCONNECTED
    }

    internal fun resetForTests() = synchronized(lock) {
        feedJob?.cancel()
        feedJob = null
        book = RelayStatusBook()
        _statuses.value = emptyMap()
    }
}
