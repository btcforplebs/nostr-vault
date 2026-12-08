package com.nostrvault.data.model.groups

import com.nostrvault.data.model.groups.GroupVoiceSpeakerPick.DWELL_MS
import com.nostrvault.data.model.groups.GroupVoiceSpeakerPick.HANDOVER_MS
import com.nostrvault.data.model.groups.GroupVoiceSpeakerPick.HOLD_MS
import com.nostrvault.data.model.groups.GroupVoiceSpeakerPick.NONE
import com.nostrvault.data.model.groups.GroupVoiceSpeakerPick.Pick
import com.nostrvault.data.model.groups.GroupVoiceSpeakerPick.deadline
import com.nostrvault.data.model.groups.GroupVoiceSpeakerPick.next
import com.nostrvault.data.model.groups.GroupVoiceSpeakerPick.showsFace
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The voice circle's face: sticky, dwell, hand-over, hold, you left out, left-room, web gate. Web twin: speakerPick. */
class GroupVoiceSpeakerPickTest {
    private val me = "m"
    private val room = setOf("m", "a", "b")

    @Test fun firstSpeakerIsLoudestOtherThanMe() {
        assertEquals("a", next(listOf("a", "b"), room, me, 0, NONE).shown)
        assertEquals("b", next(listOf("m", "b"), room, me, 0, NONE).shown)
    }

    @Test fun onlyMeTalkingIsTheGroupPicture() {
        assertNull(next(listOf("m"), room, me, 0, NONE).shown)
        // Shown before as someone else's key? Never yourself.
        assertNull(next(listOf("m"), room, "M", 0, NONE).shown)
    }

    @Test fun stickyWhileStillTalkingEvenIfSomeoneLouderStarts() {
        val a = next(listOf("a"), room, me, 0, NONE)
        val later = next(listOf("b", "a"), room, me, 5_000, a)
        assertEquals("a", later.shown)
        assertEquals(0L, later.since)
    }

    @Test fun handOverWaitsForQuietAndDwell() {
        val a = next(listOf("a"), room, me, 0, NONE)
        // a quiet at 2 s, b talking: not yet (0.6 s of quiet needed).
        val q = next(listOf("b"), room, me, 2_000, a)
        assertEquals("a", q.shown)
        assertEquals(2_000L, q.quietSince)
        assertEquals(2_000L + HANDOVER_MS, deadline(q, othersTalking = true))
        assertEquals("a", next(listOf("b"), room, me, 2_000 + HANDOVER_MS - 1, q).shown)
        val b = next(listOf("b"), room, me, 2_000 + HANDOVER_MS, q)
        assertEquals("b", b.shown)
        assertNull(b.quietSince)
    }

    @Test fun newFaceDwellsEvenIfQuietAtOnce() {
        val a = next(listOf("a"), room, me, 0, NONE)
        val q = next(listOf("b"), room, me, 100, a)
        assertEquals(DWELL_MS, deadline(q, othersTalking = true))
        assertEquals("a", next(listOf("b"), room, me, DWELL_MS - 1, q).shown)
        assertEquals("b", next(listOf("b"), room, me, DWELL_MS, q).shown)
    }

    @Test fun breathBetweenWordsKeepsTheFace() {
        val a = next(listOf("a"), room, me, 0, NONE)
        val q = next(listOf("b"), room, me, 3_000, a)
        val back = next(listOf("a", "b"), room, me, 3_300, q)
        assertEquals("a", back.shown)
        assertNull(back.quietSince)
    }

    @Test fun nobodyTalkingHoldsThenGroupPicture() {
        val a = next(listOf("a"), room, me, 0, NONE)
        val q = next(emptyList(), room, me, 3_000, a)
        assertEquals("a", q.shown)
        assertEquals(3_000L + HOLD_MS, deadline(q, othersTalking = false))
        assertEquals("a", next(emptyList(), room, me, 3_000 + HOLD_MS - 1, q).shown)
        assertEquals(NONE, next(emptyList(), room, me, 3_000 + HOLD_MS, q))
        // Only you talking counts as nobody.
        assertEquals(NONE, next(listOf("m"), room, me, 3_000 + HOLD_MS, q))
    }

    @Test fun someoneWhoLeftIsDroppedAtOnce() {
        val a = next(listOf("a"), room, me, 0, NONE)
        assertNull(next(emptyList(), setOf("m", "b"), me, 100, a).shown)
        assertEquals("b", next(listOf("b"), setOf("m", "b"), me, 100, a).shown)
    }

    @Test fun nothingPendingMeansNoTimer() {
        assertNull(deadline(NONE, othersTalking = false))
        assertNull(deadline(Pick("a", 0, null), othersTalking = true))
    }

    @Test fun outsideYourWebIsNeverPicked() {
        val trusted = setOf("a")
        val shows = { pk: String -> showsFace(pk, trusted, blocked = emptySet(), own = setOf("m")) }
        // b is louder but outside your web: a is shown.
        assertEquals("a", next(listOf("b", "a"), room, me, 0, NONE, shows).shown)
        // Only b talking: the group picture.
        assertNull(next(listOf("b"), room, me, 0, NONE, shows).shown)
    }

    @Test fun webGateFailsClosedAndBlocksWin() {
        assertFalse(showsFace("a", trusted = emptySet(), blocked = emptySet(), own = setOf("m")))
        assertTrue(showsFace("M", trusted = emptySet(), blocked = emptySet(), own = setOf("m")))
        assertTrue(showsFace("A", trusted = setOf("a"), blocked = emptySet(), own = emptySet()))
        assertFalse(showsFace("a", trusted = setOf("a"), blocked = setOf("a"), own = emptySet()))
    }
}
