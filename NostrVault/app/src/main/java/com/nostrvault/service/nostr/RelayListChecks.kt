package com.nostrvault.service

import java.util.concurrent.ConcurrentHashMap

/**
 * When each person's relay list (kind 10002) was last asked for, so a cached
 * list is asked for again after [MAX_AGE_SECONDS]: people change relays, and a
 * list kept forever sends their feed reads and replies to relays they left.
 * Kept on disk with the lists. Thread-safe. The Apple twin keeps the same age.
 */
internal class RelayListChecks {
    companion object {
        /** Others' relay lists are kept this long before they are asked for again. */
        const val MAX_AGE_SECONDS = 24 * 3_600L

        /** Stamps older than this are not saved: they are stale either way. */
        const val KEEP_SECONDS = 7 * 24 * 3_600L
    }

    private val checkedAt = ConcurrentHashMap<String, Long>()

    /** Merges stamps read from disk; a newer stamp already here wins. */
    fun load(stamps: Map<String, Long>) {
        stamps.forEach { (pubkey, at) -> checkedAt.merge(pubkey, at, ::maxOf) }
    }

    /** Records that [pubkeys]' lists were asked for at [now] (epoch seconds). */
    fun stamp(pubkeys: Collection<String>, now: Long) {
        pubkeys.forEach { checkedAt[it] = now }
    }

    /** True when [pubkey]'s list was never asked for, or not in the last [MAX_AGE_SECONDS]. */
    fun isStale(pubkey: String, now: Long): Boolean =
        now - (checkedAt[pubkey] ?: 0L) >= MAX_AGE_SECONDS

    /** The stamps worth saving: those under [KEEP_SECONDS] old. */
    fun snapshot(now: Long): Map<String, Long> =
        checkedAt.filterValues { now - it < KEEP_SECONDS }
}
