package com.nostrvault.ui.screens.dm

/**
 * Rules for sending several photos and videos in one go in a DM (Logen 2026-12-01; Apple
 * DMMultiAttach.swift): up to 10, each its own NIP-17 kind 15, sent one after another in the order
 * picked so they arrive in that order. NIP-04 has no file message and stays at one.
 */
internal object DMMultiAttach {
    const val MAX_ITEMS = 10

    /** How many more fit in a message holding [current]. NIP-04 takes one, and a new pick replaces it. */
    fun room(current: Int, nip04: Boolean): Int = if (nip04) 1 else maxOf(0, MAX_ITEMS - current)

    /** The part of [incoming] that fits, in its order. */
    fun <T> accepted(incoming: List<T>, current: Int, nip04: Boolean): List<T> =
        incoming.take(room(current, nip04))

    /** The next message's date: now, but at least a second after the one before, so a run sorts in order. */
    fun nextStamp(now: Long, after: Long?): Long = if (after == null) now else maxOf(now, after + 1)

    /** What the send button says. */
    sealed interface SendLabel {
        /** The plain arrow: words alone, or one photo or video. */
        data object Arrow : SendLabel
        /** "Send 5": more than one waiting. */
        data class Send(val count: Int) : SendLabel
        /** "Retry 2": only ones that failed are left. */
        data class Retry(val count: Int) : SendLabel
    }

    fun label(items: Int, failed: Int): SendLabel = when {
        failed > 0 && failed == items -> SendLabel.Retry(failed)
        items > 1 -> SendLabel.Send(items)
        else -> SendLabel.Arrow
    }

    /** "Sending 2 of 5…" for a run of more than one; null for a single item. */
    fun progress(index: Int, total: Int): String? = if (total > 1) "Sending ${index + 1} of $total…" else null

    /** The red line under the row: the first reason, and how many when there are several. */
    fun failureLine(items: Int, failed: Int, reason: String): String =
        if (items <= 1) reason else "$failed didn't send: $reason"
}
