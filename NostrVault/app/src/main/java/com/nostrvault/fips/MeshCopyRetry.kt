package com.nostrvault.fips

import java.util.concurrent.ConcurrentHashMap

/**
 * When [MeshCopyStarter] looks again by itself, kept in memory: each device was last tried at some time, and a copy
 * or catch-up that was cut gets a few spaced tries ([WAITS_S]) before the 15-minute check has it. No loop ever runs
 * faster than that for a device that stays away.
 */
internal class MeshCopyRetry {
    private val triedAt = ConcurrentHashMap<String, Long>()
    private val tries = ConcurrentHashMap<String, Int>()

    fun tried(peer: String, now: Long) { triedAt[peer] = now }

    /** Tried less than 15 minutes ago. */
    fun waiting(peer: String, now: Long): Boolean = triedAt[peer]?.let { now - it < MeshCopyV2.SYNC_EVERY_S } ?: false

    /** Seconds to the next spaced try with [peer], or null once they are used up. */
    fun next(peer: String): Long? = WAITS_S.getOrNull((tries.merge(peer, 1, Int::plus) ?: 1) - 1)

    fun done(peer: String) { tries.remove(peer) }

    /** The app came back or the relay came up: the spaced tries start over. */
    fun reset() = tries.clear()

    /**
     * Seconds until the first of [copied] (when each last synced) is due: 15 minutes after its last sync or try,
     * whichever is later. Between 15 seconds and 15 minutes; 15 with nobody to sync with.
     */
    fun nextCheckIn(copied: Map<String, Long>, now: Long): Long {
        val soonest = copied.minOfOrNull { (peer, last) -> maxOf(last, triedAt[peer] ?: 0) + MeshCopyV2.SYNC_EVERY_S - now }
        return (soonest ?: MeshCopyV2.SYNC_EVERY_S).coerceIn(MIN_S, MeshCopyV2.SYNC_EVERY_S)
    }

    companion object {
        val WAITS_S = listOf(15L, 60L, 300L)
        const val MIN_S = 15L
    }
}
