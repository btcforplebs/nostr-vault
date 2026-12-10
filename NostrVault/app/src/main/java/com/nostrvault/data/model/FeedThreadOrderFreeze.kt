package com.nostrvault.data.model

import java.util.Date

/**
 * Keeps the threaded feed's card order still while the reader is on it.
 *
 * [FeedThreadGrouping.build] sorts by latest activity, so a reply (your own,
 * or anyone's arriving live) lifted its card to the top, and the keyed list
 * followed it there: you replied, and were thrown back to the top of the feed.
 * Here each card keeps the sort key it had when it was first shown, so its
 * replies show inside it, in place. Cards not seen before slot in by their
 * real activity (a fresh page of older posts lands at the bottom, a newly
 * active conversation above). [resort] lets the next pass sort for real: the
 * pill, pull to refresh, the Feed tab, a feed/layout/account switch and every
 * return to the app call it. Research: RESEARCH/NV_THREADED_FEED_REPLY_ORDER.md
 * option B. iOS twin to come: `FeedThreadOrderFreeze.swift`.
 */
class FeedThreadOrderFreeze {
    private val lock = Any()
    private var keys: Map<String, Date> = emptyMap()

    /** Bumped by every [resort], so an [apply] that started before one doesn't bring the old keys back. */
    private var generation = 0L

    /** Tests only: runs between the sort and the write-back, where a [resort] can land. */
    internal var afterSort: (() -> Unit)? = null

    /**
     * Sort keys are dropped; the next [apply] takes the order as built.
     * Called on main (every return to the app): it never waits for an
     * [apply] sorting on another thread, because the sort runs outside the lock.
     */
    fun resort() = synchronized(lock) {
        keys = emptyMap()
        generation++
    }

    /** [threads] as built (newest activity first), held in the order already on screen. */
    fun apply(threads: List<FeedThread>): List<FeedThread> {
        val (held, startedAt) = synchronized(lock) { keys to generation }
        val ordered = order(threads, held)
        val next = ordered.associate { it.rootId to key(it, held) }
        afterSort?.invoke()
        synchronized(lock) {
            // A resort came in while this sorted: keep its empty keys, so the
            // pass it triggers sorts for real.
            if (generation == startedAt) keys = next
        }
        return ordered
    }

    companion object {
        /**
         * The held key, but never later than the card's own activity now.
         * A card's activity only drops when replies leave it (the Replies
         * filter turned off, a reply muted or deleted); its old key then
         * named a reply no longer shown, and the parent sat above newer
         * posts. With replies off the order is the posts' own time (Logen
         * 2026-12-10).
         */
        private fun key(thread: FeedThread, keys: Map<String, Date>): Date {
            val held = keys[thread.rootId] ?: return thread.latestActivity
            return if (held.after(thread.latestActivity)) thread.latestActivity else held
        }

        /**
         * Sorts [threads] by their frozen key from [keys], or by their own
         * latest activity when they have none. Ties keep the order given.
         */
        fun order(threads: List<FeedThread>, keys: Map<String, Date>): List<FeedThread> {
            if (keys.isEmpty()) return threads
            return threads.withIndex()
                .sortedWith(
                    compareByDescending<IndexedValue<FeedThread>> { key(it.value, keys) }
                        .thenBy { it.index },
                )
                .map { it.value }
        }
    }
}
