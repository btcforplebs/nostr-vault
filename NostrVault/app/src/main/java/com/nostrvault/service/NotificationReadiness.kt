package com.nostrvault.service

import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.withTimeoutOrNull

/**
 * How long a note alert waits for what it shows (RT-3). The note and its
 * author's profile and picture are fetched side by side within [CAP_MS]:
 * one after the other they held an alert about 3 s past its marker. What
 * arrived by then shows; a missing name or picture shows without. A note
 * under mute rules still waits the full [MUTED_NOTE_MS] for its text, so a
 * muted note can't slip through on a short wait. iOS: NotificationReadiness.swift.
 */
object NotificationReadiness {
    const val CAP_MS = 800L
    const val MUTED_NOTE_MS = 3_000L
    const val POLL_MS = 250L

    /** [read] until it answers non-null or [capMs] passes. */
    suspend fun <T : Any> poll(capMs: Long, pollMs: Long = POLL_MS, read: suspend () -> T?): T? =
        withTimeoutOrNull(capMs) {
            var found = read()
            while (found == null) { delay(pollMs); found = read() }
            found
        }

    /** [note] and [author] at the same time. */
    suspend fun <A, B> both(note: suspend () -> A, author: suspend () -> B): Pair<A, B> = coroutineScope {
        val n = async { note() }
        val a = async { author() }
        n.await() to a.await()
    }
}
