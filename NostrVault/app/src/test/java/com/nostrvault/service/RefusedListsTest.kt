package com.nostrvault.service

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/** Follow lists every relay refused, and the real list under them (Tron, #4130 and #4135). */
class RefusedListsTest {
    private fun copy(at: Long) = ContactManager.ListCopy("me", listOf(listOf("p", "$at")), "", at)

    @Test
    fun `two refused edits in a row go back to the list before both`() {
        val lists = RefusedLists()
        lists.refused(copy(3), copy(2))
        assertEquals(copy(2), lists.settled(copy(3)))
        lists.refused(copy(2), copy(1))
        assertEquals(copy(1), lists.settled(copy(3)))
        assertEquals(copy(4), lists.settled(copy(4)))
        assertEquals(null, lists.settled(null))
    }

    @get:Rule val tmp = TemporaryFolder()

    private fun opened() = RefusedLists { tmp.root }

    @Test
    fun `they are known after a relaunch, each account's in its own file`() {
        val list = ContactManager.ListCopy("me", listOf(listOf("p", "x", "wss://r", "An \"é\""), listOf("t", "nostr")), "{\"a\":1}", 5)
        opened().apply { refused(copy(3), copy(1)); refused(list, copy(3)) }
        val again = opened()
        assertEquals(copy(1), again.settled(list))
        assertEquals(copy(1), again.settled(copy(3)))
        assertEquals(copy(1), again.settled(copy(1)))
        assertFalse(again.isRefused(copy(3).copy(owner = "other")))
        assertEquals("another account's date stands", 8L, again.notBefore("other", 7))
        assertEquals(6L, again.notBefore("me", 2))
        assertEquals(listOf("refused_follow_lists_me.json"), tmp.root.list()!!.toList())
        // One more after the relaunch keeps the ones before.
        again.refused(copy(9), copy(4))
        assertEquals(copy(1), opened().settled(list))
    }

    @Test
    fun `refused with no list before it, there is still none after a relaunch`() {
        opened().refused(copy(3), ContactManager.ListCopy("me", emptyList(), "", 0))
        assertEquals(null, opened().settled(copy(3)))
        assertTrue(opened().isRefused(copy(3)))
    }

    @Test
    fun `past 20 the older ones are still refused, and go back to a list still kept`() {
        val lists = opened()
        for (at in 1L..25L) lists.refused(copy(100 + at), copy(if (at <= 5) at else 50))
        lists.refused(copy(200), copy(125))
        val again = opened()
        assertEquals((101L..125L).toList(), (101L..125L).filter { again.isRefused(copy(it)) })
        assertEquals(copy(50), again.settled(copy(200)))
        assertEquals(copy(50), again.settled(copy(110)))
        assertEquals("the list under it isn't kept: none known, never the refused one", null, again.settled(copy(101)))
        assertTrue(again.lost(copy(101)))
        assertFalse(again.lost(copy(110)))
        assertTrue(again.names("me", ContactManager.parseContactList(copy(101).tags).pubkeys, 101))
        // One of the older ones on an own relay after all.
        again.taken(copy(101))
        assertFalse(opened().isRefused(copy(101)))
    }

    @Test
    fun `the last real list is the newest one under any, but not one dated far ahead or a refused one`() {
        val ahead = System.currentTimeMillis() / 1000 + 86_400
        val lists = opened()
        assertEquals(null, lists.lastReal("me"))
        lists.refused(copy(3), copy(0))
        assertEquals("built on no list", null, lists.lastReal("me"))
        lists.refused(copy(9), copy(7))
        lists.refused(copy(10), copy(9))
        lists.refused(copy(8), copy(5))
        lists.refused(copy(ahead + 1), copy(ahead))
        assertEquals(copy(7), lists.lastReal("me"))
    }

    @Test
    fun `one taken is what a later one, refused too, goes back to`() {
        opened().apply { refused(copy(3), copy(1)); refused(copy(4), copy(3)); refused(copy(5), copy(4)) }
        opened().taken(copy(3))
        assertEquals(copy(3), opened().settled(copy(5)))
        assertEquals("a refusal that came in late counts again", copy(1), opened().apply { refused(copy(3), copy(1)) }.settled(copy(5)))
        assertEquals(3L, opened().apply { taken(copy(3)) }.settledDate("me", 5))
    }

    @Test
    fun `a file that can't be read is none, and one that goes in circles ends`() {
        val file = File(tmp.root, "refused_follow_lists_me.json")
        file.writeText("{\"lists\":[")
        assertEquals(copy(125), opened().settled(copy(125)))
        opened().apply { refused(copy(3), copy(2)); refused(copy(2), copy(3)) }
        assertEquals(null, opened().settled(copy(3)))
    }

    @Test
    fun `saving never holds up the caller, and the last save is the one on disk`() {
        val file = File(tmp.root, "refused_follow_lists_me.json")
        val lists = opened()
        assertFalse(lists.isRefused(copy(1)))
        val busy = CountDownLatch(1)
        RefusedLists.writer.execute { busy.await(10, TimeUnit.SECONDS) }
        try {
            for (at in 1L..15L) lists.refused(copy(100 + at), copy(at))
            lists.taken(copy(115))
            assertTrue("known at once", lists.isRefused(copy(114)))
            assertFalse("written while the caller waited", file.exists())
        } finally {
            busy.countDown()
        }
        val again = opened()
        assertEquals((101L..114L).toList(), (101L..115L).filter { again.isRefused(copy(it)) })
    }

    @Test
    fun `a new list is dated after the last real one too, when that is a little ahead`() {
        val soon = System.currentTimeMillis() / 1000 + 600
        val lists = opened()
        lists.refused(copy(5), copy(soon))
        assertEquals(soon + 1, lists.notBefore("me", 7))
    }
}
