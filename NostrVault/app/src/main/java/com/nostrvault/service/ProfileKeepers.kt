package com.nostrvault.service

import java.util.concurrent.ConcurrentHashMap

/**
 * People whose saved profile is never trimmed away, however long ago it was
 * fetched: everyone you follow and everyone you have a conversation with, for
 * every account opened since the app started. Without this the cache kept only
 * whoever was looked up last, so names you know went missing from search and
 * Messages (search audit finding 6).
 */
class ProfileKeepers(private val now: () -> Long = System::currentTimeMillis) {
    private val startedAt = now()
    private val kept: MutableSet<String> = ConcurrentHashMap.newKeySet()

    fun keep(pubkeys: Collection<String>) { kept.addAll(pubkeys) }

    fun all(): Set<String> = kept

    /**
     * Whether follows and conversations have had time to load. Until then a
     * trim can't know whom to keep, so it waits (up to [STARTUP_MAX] profiles).
     */
    val settled: Boolean get() = now() - startedAt >= SETTLE_MS

    companion object {
        const val SETTLE_MS = 60_000L
        const val STARTUP_MAX = 20_000
    }
}
