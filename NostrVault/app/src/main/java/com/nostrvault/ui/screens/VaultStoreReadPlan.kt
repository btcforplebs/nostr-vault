package com.nostrvault.ui.screens

/**
 * Which Vault store read a refresh gets (LogePhone freeze, 2026-12-05).
 * Twin of Apple VaultStoreReadPlan.swift (#3162).
 *
 * Every inbox tick, stored-note marker and sync round used to re-read the
 * whole window from the store (2 x 500 rows), parse every row again and
 * check every zap on the main thread. On a busy morning that is a read every
 * few seconds for as long as the app runs, in the background too.
 *
 * Now:
 * - a whole read at most once per [WHOLE_FLOOR_MS] for the same account and
 *   events generation (the store still answers "unchanged" when nothing was
 *   written), so a note stored late with an older date (Logen 11-14) still
 *   shows within a minute: a since-read asks for the whole read due at the
 *   floor ([wholeDueInMs]);
 * - in between, only what is dated since the newest held event, less
 *   [SLACK_SECONDS] for clocks and late relays;
 * - no reads while the app is off screen: the return's read takes them.
 */
class VaultStoreReadPlan {
    sealed interface Read {
        data object Whole : Read
        data class Since(val since: Long) : Read
    }

    private var lastWholeKey: String? = null
    private var lastWholeAt: Long = 0

    /** Whole until this key has a whole answer under [WHOLE_FLOOR_MS] old and rows to count from; then a since-read. */
    @Synchronized
    fun read(key: String, nowMs: Long, newestHeld: Long?): Read {
        val newest = newestHeld ?: return Read.Whole
        if (lastWholeKey != key || nowMs - lastWholeAt >= WHOLE_FLOOR_MS || nowMs < lastWholeAt) return Read.Whole
        val nowSeconds = nowMs / 1000
        return Read.Since(maxOf(0, minOf(newest, nowSeconds) - SLACK_SECONDS))
    }

    /** How long until the next whole read is due for [key] (0: now). */
    @Synchronized
    fun wholeDueInMs(key: String, nowMs: Long): Long =
        if (lastWholeKey != key) 0 else (lastWholeAt + WHOLE_FLOOR_MS - nowMs).coerceAtLeast(0)

    /** A whole read for [key], asked at [atMs], answered (rows or unchanged). */
    @Synchronized
    fun wholeAnswered(key: String, atMs: Long) {
        lastWholeKey = key
        lastWholeAt = atMs
    }

    @Synchronized
    fun forget() {
        lastWholeKey = null
        lastWholeAt = 0
    }

    companion object {
        const val WHOLE_FLOOR_MS = 60_000L
        const val SLACK_SECONDS = 600L

        /** The read key: the account and the events generation (a switch dropped the rows, so the next read is whole). */
        fun key(owner: String, generation: Int): String = "${owner.lowercase()}|$generation"
    }
}
