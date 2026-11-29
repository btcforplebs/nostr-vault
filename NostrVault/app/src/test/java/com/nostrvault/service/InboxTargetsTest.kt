package com.nostrvault.service

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class InboxTargetsTest {
    private fun hex(c: Char) = c.toString().repeat(64)
    private val me = hex('a')
    private val alice = hex('b')
    private val bob = hex('c')
    private val carol = hex('d')

    @Test
    fun everyTaggedPersonButTheAuthor() {
        val tags = listOf(listOf("e", "x"), listOf("p", me), listOf("p", alice), listOf("p", bob), listOf("p", alice))
        assertEquals(listOf(alice, bob), InboxTargets.people(1, tags, me))
    }

    @Test
    fun authorFirstIsSkippedNotTheOthers() {
        // Old rule: only the first p, even when it was the author.
        assertEquals(listOf(carol), InboxTargets.people(1111, listOf(listOf("p", me), listOf("p", carol)), me))
    }

    @Test
    fun listsAndProfilesNeverGoToInboxes() {
        val tags = listOf(listOf("p", alice), listOf("p", bob))
        for (kind in listOf(0, 3, 4, 10000, 10002, 30023)) {
            assertTrue("kind $kind", InboxTargets.people(kind, tags, me).isEmpty())
        }
        for (kind in listOf(1, 6, 7, 16, 1111, 1068, 1018)) {
            assertEquals("kind $kind", listOf(alice, bob), InboxTargets.people(kind, tags, me))
        }
    }

    @Test
    fun atMostTwelvePeopleAndOnlyHexKeys() {
        val many = (0 until 20).map { listOf("p", it.toString(16).padStart(64, '0')) }
        assertEquals(InboxTargets.MAX_PEOPLE, InboxTargets.people(1, many + listOf(listOf("p", "npub1xyz")), me).size)
        assertEquals(listOf(alice), InboxTargets.people(1, listOf(listOf("p", "npub1xyz"), listOf("p", alice.uppercase())), me))
    }

    @Test
    fun threeRelaysEachNoRepeatsNoBlastrNoLoopback() {
        val inboxes = mapOf(
            alice to listOf("wss://blastr.f7z.xyz", "wss://one.example", "ws://127.0.0.1:3355", "wss://two.example", "wss://three.example", "wss://four.example"),
            bob to listOf("wss://ONE.example", "wss://five.example"),
        )
        assertEquals(
            listOf("wss://one.example", "wss://two.example", "wss://three.example", "wss://five.example"),
            InboxTargets.relays(listOf(alice, bob, carol), inboxes),
        )
        assertEquals(listOf(carol), InboxTargets.unknown(listOf(alice, bob, carol), inboxes))
    }

    @Test
    fun typedMentionSurvivesTheCapInABigThread() {
        // Tron M1 on #2753: parent + 12 inherited thread p tags, then the typed mention.
        val parent = hex('e')
        val inherited = (0 until 12).map { it.toString(16).padStart(64, '1') }
        val typed = hex('f')
        val tags = listOf(listOf("p", parent)) + inherited.map { listOf("p", it) } + listOf(listOf("p", typed))
        val people = InboxTargets.people(1, tags, me, mentioned = listOf(typed.uppercase()))
        assertEquals(InboxTargets.MAX_PEOPLE, people.size)
        assertEquals(listOf(parent, typed), people.take(2))
        assertEquals(inherited.take(10), people.drop(2))
    }

    @Test
    fun mentionNotTaggedOrTheAuthorIsNotAdded() {
        val tags = listOf(listOf("p", alice), listOf("p", bob))
        assertEquals(listOf(alice, bob), InboxTargets.people(1, tags, me, mentioned = listOf(carol, me, bob)))
    }

    @Test
    fun noInboxFoundIsNotAskedAgainUntilItsTime() {
        val inboxes = mapOf(alice to listOf("wss://one.example"))
        val skip = mapOf(bob to 1_000L)
        assertEquals(listOf(carol), InboxTargets.unknown(listOf(alice, bob, carol), inboxes, skip, nowMs = 999L))
        assertEquals(listOf(bob, carol), InboxTargets.unknown(listOf(alice, bob, carol), inboxes, skip, nowMs = 1_000L))
    }
}
