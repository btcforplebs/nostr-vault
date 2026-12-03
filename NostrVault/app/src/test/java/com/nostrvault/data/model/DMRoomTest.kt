package com.nostrvault.data.model

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Groups plan §4: a message to several people is one room keyed by everyone in it but you. */
class DMRoomTest {
    private val me = "a".repeat(64)
    private val alice = "b".repeat(64)
    private val bob = "c".repeat(64)
    private val carol = "d".repeat(64)

    @Test
    fun `a one-to-one message keeps the person's pubkey as its id`() {
        assertEquals(alice, DMRoom.id(alice, listOf(me), me))
        assertEquals(alice, DMRoom.id(me, listOf(alice), me))
        assertEquals(me, DMRoom.id(me, listOf(me), me)) // a note to yourself
    }

    @Test
    fun `everyone in it but you, sorted, whoever sent it`() {
        val fromAlice = DMRoom.id(alice, listOf(me, carol, bob), me)
        val fromMe = DMRoom.id(me, listOf(bob, alice, carol), me)
        val fromCarol = DMRoom.id(carol.uppercase(), listOf(bob, alice, me), me)
        assertEquals("room:$alice,$bob,$carol", fromAlice)
        assertEquals(fromAlice, fromMe)
        assertEquals(fromAlice, fromCarol)
        assertEquals(listOf(alice, bob, carol), DMRoom.members(fromAlice))
        assertTrue(DMRoom.isRoom(fromAlice))
        assertFalse(DMRoom.isRoom(alice))
    }

    @Test
    fun `a malformed p is skipped`() {
        assertEquals(alice, DMRoom.id(alice, listOf(me, "npub1xyz", ""), me))
    }

    @Test
    fun `send members are checked again`() {
        assertEquals(listOf(alice, bob), DMRoom.sendMembers("room:$alice,$bob", me))
        assertNull(DMRoom.sendMembers(alice, me))
        assertNull(DMRoom.sendMembers("room:$alice,$me", me))
        assertNull(DMRoom.sendMembers("room:$alice,nothex", me))
        val many = (1..26).map { it.toString(16).padStart(64, '0') }
        assertNull(DMRoom.sendMembers("room:" + many.joinToString(","), me))
        assertEquals(25, DMRoom.sendMembers("room:" + many.take(25).joinToString(","), me)?.size)
    }

    @Test
    fun `a room is hidden only when everyone else in it is blocked`() {
        val room = "room:$alice,$bob"
        assertFalse(DMRoom.isBlocked(room, setOf(alice)))
        assertTrue(DMRoom.isBlocked(room, setOf(alice, bob)))
        assertTrue(DMRoom.isBlocked(alice, setOf(alice)))
        assertEquals(listOf("x"), BlockedPeople.visibleConversations(listOf("x", alice), setOf(alice)) { if (it == "x") room else it })
        assertEquals(listOf("hi"), BlockedPeople.visibleInRoom(room, listOf("hi", "spam"), setOf(alice)) { if (it == "spam") alice else bob })
        assertEquals(2, BlockedPeople.visibleInRoom(alice, listOf("hi", "spam"), setOf(alice)) { alice }.size)
    }

    @Test
    fun `a room is in the inbox when any member is trusted`() {
        val room = "room:$alice,$bob"
        assertTrue(DMTrust.isInbox(room, youWrote = false, trusted = setOf(bob), own = emptySet()))
        assertFalse(DMTrust.isInbox(room, youWrote = false, trusted = setOf(carol), own = emptySet()))
    }

    @Test
    fun `the missed members are named in room order`() {
        assertEquals(listOf(bob), DMRoomDelivery.missed(listOf(alice, bob, carol), mapOf(alice to true, bob to false, carol to true)))
        assertEquals(emptyList<String>(), DMRoomDelivery.missed(listOf(alice), mapOf(alice to true)))
        assertEquals("Not delivered to Bob: x", DMRoomDelivery.text(listOf("Bob"), "x"))
        assertEquals("Not delivered to Bob and 1 other: x", DMRoomDelivery.text(listOf("Bob", "Carol"), "x"))
        assertEquals("Not delivered to Bob and 2 others: x", DMRoomDelivery.text(listOf("Bob", "Carol", "Dan"), "x"))
        assertEquals("A and B", DMRoomDelivery.title(listOf("A", "B")))
        assertEquals("A, B and 2 others", DMRoomDelivery.title(listOf("A", "B", "C", "D")))
    }
}
