package com.nostrvault.service

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonPrimitive

/**
 * When the feed's injection tells the Vault to re-read its store. The
 * injection used to send and hang up after 300 ms with no word to the Vault,
 * so a mention the feed showed waited for the next unrelated refresh. Now an
 * injection is "done" only on the relay's accepted OK, and an OK inside the
 * 30 s gap is answered by one post at the gap's end instead of being dropped.
 * Apple: InjectionNotifyGate (#2932).
 */
object InjectionNotifyGate {
    /** Fewest ms between two posts (each one refreshes the Vault). */
    const val MIN_GAP_MS = 30_000L

    /** Quiet time after an OK, so a burst of OKs makes one post. */
    const val SETTLE_MS = 1_000L

    /**
     * When to post for a relay OK that arrived at [now], or null when a post
     * is already scheduled (it comes later than this OK, so it covers it).
     */
    fun fireAt(now: Long, lastPost: Long, pending: Long?): Long? {
        if (pending != null) return null
        return maxOf(now + SETTLE_MS, lastPost + MIN_GAP_MS)
    }

    /** Whether a relay message is an accepted `["OK", id, true, …]`; a refusal stored nothing. */
    fun isAcceptedOK(text: String): Boolean {
        if (!text.startsWith("[\"OK\"")) return false
        return runCatching {
            val arr = Json.parseToJsonElement(text).jsonArray
            arr.size >= 3 && arr[2].jsonPrimitive.booleanOrNull == true
        }.getOrDefault(false)
    }

    /** Whether a relay message is the `["OK", eventId, …]` answer, accepted or refused. */
    fun answers(text: String, eventId: String): Boolean {
        if (!text.startsWith("[\"OK\"")) return false
        return runCatching {
            Json.parseToJsonElement(text).jsonArray.getOrNull(1)?.jsonPrimitive?.contentOrNull == eventId
        }.getOrDefault(false)
    }

    private val _ticks = MutableStateFlow(0L)

    /** Moves once per post: the Vault re-reads its store (Apple .feedInjectionComplete). */
    val ticks: StateFlow<Long> = _ticks.asStateFlow()

    private val lock = Any()
    private var lastPost = Long.MIN_VALUE / 2
    private var pending: Long? = null

    /** The relay stored an injected event: post trailing-edge on [scope]. */
    fun answered(scope: CoroutineScope, now: Long = System.currentTimeMillis()) {
        val fire = synchronized(lock) {
            fireAt(now, lastPost, pending)?.also { pending = it }
        } ?: return
        scope.launch {
            try {
                delay((fire - now).coerceAtLeast(0))
                synchronized(lock) { lastPost = System.currentTimeMillis() }
                _ticks.update { it + 1 }
            } finally {
                // Cleared even when cancelled, so a later OK can post again.
                synchronized(lock) { pending = null }
            }
        }
    }
}
