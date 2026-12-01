package com.nostrvault.ui.screens.dm

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Several photos and videos in one DM (Logen 2026-12-01; Apple DMMultiAttachTests). */
class DMMultiAttachTest {
    @Test fun `room caps at ten`() {
        assertEquals(10, DMMultiAttach.room(0, nip04 = false))
        assertEquals(3, DMMultiAttach.room(7, nip04 = false))
        assertEquals(0, DMMultiAttach.room(10, nip04 = false))
        assertEquals(0, DMMultiAttach.room(12, nip04 = false))
    }

    @Test fun `NIP-04 stays at one`() {
        assertEquals(1, DMMultiAttach.room(0, nip04 = true))
        assertEquals("a new pick replaces the one there", 1, DMMultiAttach.room(1, nip04 = true))
        assertEquals(listOf(1), DMMultiAttach.accepted(listOf(1, 2, 3), 0, nip04 = true))
    }

    @Test fun `accepted keeps order and cuts`() {
        assertEquals(listOf(1, 2, 3, 4), DMMultiAttach.accepted((1..6).toList(), 6, nip04 = false))
        assertEquals(emptyList<Int>(), DMMultiAttach.accepted(listOf(1), 10, nip04 = false))
    }

    @Test fun `stamps always climb`() {
        assertEquals(100L, DMMultiAttach.nextStamp(100, null))
        assertEquals("same second still sorts below", 101L, DMMultiAttach.nextStamp(100, 100))
        assertEquals("a fast run keeps climbing", 105L, DMMultiAttach.nextStamp(100, 104))
        assertEquals("a slow upload uses the clock", 200L, DMMultiAttach.nextStamp(200, 104))
        var last: Long? = 50
        val seen = (0 until 10).map { DMMultiAttach.nextStamp(50, last).also { s -> last = s } }
        assertEquals((51L..60L).toList(), seen)
    }

    @Test fun `button label`() {
        assertEquals(DMMultiAttach.SendLabel.Arrow, DMMultiAttach.label(0, 0))
        assertEquals(DMMultiAttach.SendLabel.Arrow, DMMultiAttach.label(1, 0))
        assertEquals(DMMultiAttach.SendLabel.Send(5), DMMultiAttach.label(5, 0))
        assertEquals(DMMultiAttach.SendLabel.Retry(1), DMMultiAttach.label(1, 1))
        assertEquals("a new pick next to failures sends all", DMMultiAttach.SendLabel.Send(3), DMMultiAttach.label(3, 2))
    }

    @Test fun `progress and failure lines`() {
        assertNull(DMMultiAttach.progress(0, 1))
        assertEquals("Sending 2 of 5…", DMMultiAttach.progress(1, 5))
        assertEquals("Upload failed", DMMultiAttach.failureLine(1, 1, "Upload failed"))
        assertEquals("2 didn't send: Upload failed", DMMultiAttach.failureLine(5, 2, "Upload failed"))
    }

    @Test fun `a run that failed after the chat closed says how many`() {
        assertEquals("1 photo or video to Sam didn't send. Attach it again.", DMSendFailure.leftChatMediaFailure("Sam", 1))
        assertEquals("3 photos or videos to Sam didn't send. Attach them again.", DMSendFailure.leftChatMediaFailure("Sam", 3))
    }
}
