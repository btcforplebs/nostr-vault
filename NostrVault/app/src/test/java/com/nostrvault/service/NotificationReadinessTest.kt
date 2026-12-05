package com.nostrvault.service

import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.currentTime
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * RT-3, in virtual time. Modelled marker: the note is readable 1 200 ms after
 * it is asked for, the author's profile 1 500 ms after its fetch starts.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class NotificationReadinessTest {
    private class Source(val scope: TestScope, val readyAfterMs: Long) {
        private var askedAt = -1L
        fun read(): String? {
            if (askedAt < 0) askedAt = scope.currentTime
            return if (scope.currentTime - askedAt >= readyAfterMs) "ready" else null
        }
    }

    @Test fun `note and profile side by side reach the tray by the cap`() = runTest {
        // Before: the note's wait, then the profile's (its fetch only starting then).
        val noteB = Source(this, 1_200); val profileB = Source(this, 1_500)
        val t0 = currentTime
        NotificationReadiness.poll(3_000) { noteB.read() }
        NotificationReadiness.poll(3_000) { profileB.read() }
        val before = currentTime - t0

        val note = Source(this, 1_200); val profile = Source(this, 1_500)
        val t1 = currentTime
        val (n, p) = NotificationReadiness.both(
            { NotificationReadiness.poll(NotificationReadiness.CAP_MS) { note.read() } },
            { NotificationReadiness.poll(NotificationReadiness.CAP_MS) { profile.read() } },
        )
        val after = currentTime - t1
        println("RT-3 marker-to-tray (modelled): before=$before ms after=$after ms")
        assertEquals(2_750L, before)
        assertTrue(after <= NotificationReadiness.CAP_MS)
        // Too slow for the cap: the alert goes without them.
        assertNull(n); assertNull(p)
    }

    @Test fun `fast note and profile show both, waiting only for the slower`() = runTest {
        val note = Source(this, 300); val profile = Source(this, 500)
        val (n, p) = NotificationReadiness.both(
            { NotificationReadiness.poll(NotificationReadiness.CAP_MS) { note.read() } },
            { NotificationReadiness.poll(NotificationReadiness.CAP_MS) { profile.read() } },
        )
        assertEquals("ready", n); assertEquals("ready", p)
        assertEquals(500L, currentTime)
    }
}
