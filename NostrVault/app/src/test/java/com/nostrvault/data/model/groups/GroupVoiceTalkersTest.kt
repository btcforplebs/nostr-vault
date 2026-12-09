package com.nostrvault.data.model.groups

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * Who the "in a room" bar names as talking, with faces (Logen 1ec19747): the
 * SPEAKER pick leads, others stay for the pick's hold, never you, no
 * stranger's face, and the line reads naturally for 1, 2, 3 and more.
 * Same cases as Apple's GroupVoiceTalkersTests (#3343).
 */
class GroupVoiceTalkersTest {
    private val me = "c".repeat(64)
    private val alice = "a".repeat(64)
    private val bob = "b".repeat(64)
    private val dan = "d".repeat(64)
    private val stranger = "e".repeat(64)
    private val t0 = 1_000_000_000L
    private val room = setOf(alice, bob, dan, stranger)
    private val shows: (String) -> Boolean = { it != "e".repeat(64) }

    private fun step(t: GroupVoiceTalkers, speaking: List<String>, at: Double, room: Set<String> = this.room) =
        t.next(speaking, room, me, t0 + (at * 1000).toLong(), shows)

    private fun name(pk: String) = mapOf(alice to "Alice", bob to "Bob", dan to "Dan", stranger to "Eve")[pk] ?: "?"

    @Test fun `nobody talking says nothing`() {
        val t = step(GroupVoiceTalkers(), emptyList(), 0.0)
        assertEquals(emptyList<String>(), t.talkers)
        assertNull(t.line(::name))
        assertNull(t.deadline)
    }

    @Test fun `one talker`() {
        val t = step(GroupVoiceTalkers(), listOf(alice), 0.0)
        assertEquals(listOf(alice), t.talkers)
        assertEquals(listOf(alice), t.faces(shows))
        assertEquals("Alice is talking", t.line(::name))
    }

    @Test fun `your own voice is never named`() {
        assertEquals(listOf(alice), step(GroupVoiceTalkers(), listOf(me, alice), 0.0).talkers)
        assertNull(step(GroupVoiceTalkers(), listOf(me), 0.0).line(::name))
    }

    @Test fun `the lead is the folded circle's face, so they agree`() {
        var t = step(GroupVoiceTalkers(), listOf(alice), 0.0)
        t = step(t, listOf(bob, alice), 0.5)
        assertEquals(alice, t.pick.shown)
        assertEquals(listOf(alice, bob), t.talkers)
        assertEquals("Alice and Bob are talking", t.line(::name))
    }

    @Test fun `breaths don't flicker the line`() {
        var t = step(GroupVoiceTalkers(), listOf(alice, bob), 0.0)
        t = step(t, listOf(alice), 0.4)
        assertEquals(listOf(alice, bob), t.talkers)
        t = step(t, listOf(alice), 1.9)
        assertEquals(listOf(alice, bob), t.talkers)
        t = step(t, listOf(alice), 2.0)
        assertEquals(listOf(alice), t.talkers)
    }

    @Test fun `order stays while taking turns`() {
        var t = step(GroupVoiceTalkers(), listOf(alice), 0.0)
        t = step(t, listOf(bob), 0.2)
        t = step(t, listOf(dan, bob), 0.4)
        t = step(t, listOf(dan), 0.6)
        assertEquals(listOf(alice, bob, dan), t.talkers)
        assertEquals("Alice, Bob and Dan are talking", t.line(::name))
    }

    @Test fun `more than three counts the rest`() {
        val t = step(GroupVoiceTalkers(), listOf(alice, bob, dan, stranger), 0.0)
        assertEquals("Alice, Bob and 2 others are talking", t.line(::name))
        assertEquals(3, t.faces(shows).size)
    }

    @Test fun `the short line fits the bar`() {
        assertEquals("Alice and Bob are talking", step(GroupVoiceTalkers(), listOf(alice, bob), 0.0).line(::name, short = true))
        assertEquals("Alice and 2 others are talking", step(GroupVoiceTalkers(), listOf(alice, bob, dan), 0.0).line(::name, short = true))
    }

    @Test fun `a stranger is named but gets no face`() {
        val t = step(GroupVoiceTalkers(), listOf(stranger), 0.0)
        assertNull(t.pick.shown)
        assertEquals("Eve is talking", t.line(::name))
        assertEquals(emptyList<String>(), t.faces(shows))
    }

    @Test fun `faces cap at three and skip strangers`() {
        val t = step(GroupVoiceTalkers(), listOf(stranger, alice, bob, dan), 0.0)
        assertEquals(listOf(alice, bob, dan), t.faces(shows))
    }

    @Test fun `leaving the room drops them at once`() {
        var t = step(GroupVoiceTalkers(), listOf(alice, bob), 0.0)
        t = step(t, listOf(alice), 0.3, room = setOf(alice))
        assertEquals(listOf(alice), t.talkers)
    }

    @Test fun `the deadline is the next expiry`() {
        var t = step(GroupVoiceTalkers(), listOf(alice, bob), 0.0)
        t = step(t, listOf(alice), 0.5)
        assertEquals(t0 + GroupVoiceSpeakerPick.HOLD_MS, t.deadline)
        t = step(t, listOf(alice), 2.0)
        assertEquals(listOf(alice), t.talkers)
    }

    @Test fun `everyone quiet empties once the hold ends`() {
        var t = step(GroupVoiceTalkers(), listOf(alice), 0.0)
        t = step(t, emptyList(), 1.0)
        assertEquals("Alice is talking", t.line(::name))
        t = step(t, emptyList(), 3.0)
        assertNull(t.line(::name))
        assertNull(t.deadline)
    }

    @Test fun `keys are compared lowercase`() {
        val t = step(GroupVoiceTalkers(), listOf(alice.uppercase(), me.uppercase()), 0.0)
        assertEquals(listOf(alice), t.talkers)
    }
}
