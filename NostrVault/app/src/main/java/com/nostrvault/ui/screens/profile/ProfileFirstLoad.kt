package com.nostrvault.ui.screens.profile

import com.nostrvault.data.remote.LookupSocketPool

/**
 * When a profile's first load is over, so the spinner can stop.
 *
 * The vault relay answers "nothing" for a stranger in a few milliseconds.
 * Ending on that first EOSE showed an empty profile before any outside relay
 * had replied. So EOSEs only count from the relays that hold this person's
 * posts: their write relays from their kind 10002, or, when no list turns
 * up, [FALLBACK_RELAYS]. The load is over once their relay list is settled
 * (found, or given up on) and every one of those relays has sent EOSE, or
 * one of them has and the rest had [GRACE_MS] more: one dead outbox relay
 * held the spinner and "load more" for the full 8 s cap (fix 5,
 * NV_PROFILE_LOAD_ANDROID 2026-12-07). A relay whose socket fails counts as
 * answered ([onFailed]).
 *
 * Not thread-safe on its own; the view model calls it under its lock.
 */
class ProfileFirstLoad(private val clock: () -> Long = System::currentTimeMillis) {
    /** Relays whose EOSE the load waits for, keyed by [LookupSocketPool.relayKey]. */
    private val waitingOn = mutableSetOf<String>()
    /** When each relay answered (EOSE) or failed. */
    private val answered = mutableMapOf<String, Long>()
    private var listSettled = false

    /** Their write relays are known; the load waits for them. */
    fun outboxKnown(outbox: List<String>) {
        listSettled = true
        outbox.forEach { waitingOn.add(LookupSocketPool.relayKey(it)) }
    }

    /** No relay list turned up in time; the load waits for the fallback relays instead. */
    fun noOutbox() {
        listSettled = true
        FALLBACK_RELAYS.forEach { waitingOn.add(LookupSocketPool.relayKey(it)) }
    }

    /** [relayUrl] finished the first page. Returns true when the load is over. */
    fun onEose(relayUrl: String): Boolean {
        answered.getOrPut(LookupSocketPool.relayKey(relayUrl)) { clock() }
        return isDone()
    }

    /** [relayUrl]'s socket was refused or dropped: it won't answer, so it counts as answered. */
    fun onFailed(relayUrl: String): Boolean = onEose(relayUrl)

    /** When the first awaited relay answered; null while none has. */
    fun firstAnswerAt(): Long? = waitingOn.mapNotNull { answered[it] }.minOrNull()

    private var graceArmed = false

    /**
     * Once: the ms until [GRACE_MS] after the first awaited answer, for the
     * view model to check again then. Null when done, already armed, or no
     * awaited relay has answered yet.
     */
    fun graceTimerMs(): Long? {
        if (graceArmed || isDone()) return null
        val first = firstAnswerAt() ?: return null
        graceArmed = true
        return (first + GRACE_MS - clock()).coerceAtLeast(0)
    }

    fun isDone(): Boolean {
        if (!listSettled || waitingOn.isEmpty()) return false
        if (answered.keys.containsAll(waitingOn)) return true
        val first = firstAnswerAt() ?: return false
        return clock() - first >= GRACE_MS
    }

    companion object {
        /**
         * Asked when someone has no relay list: primus (the social graph's
         * index) beside open relays, which also see people outside it. Never
         * nos.lol (Logen 2026-11-29).
         */
        val FALLBACK_RELAYS = listOf(
            "wss://primus.nostr1.com",
            "wss://relay.primal.net",
            "wss://relay.snort.social",
        )
        /** How long to wait for their kind 10002 before using [FALLBACK_RELAYS]. */
        const val LIST_WAIT_MS = 6_000L
        /** How long the other awaited relays get after the first one's EOSE. */
        const val GRACE_MS = 1_500L
        /** How long the outbox or fallback relays get to send EOSE once asked. */
        const val EOSE_WAIT_MS = 8_000L
    }
}
