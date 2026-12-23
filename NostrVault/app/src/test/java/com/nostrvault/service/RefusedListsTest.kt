package com.nostrvault.service

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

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
    fun `the last 20 are kept, and a file that can't be read is none`() {
        val lists = opened()
        for (at in 1L..25L) lists.refused(copy(100 + at), copy(at))
        assertEquals((106L..125L).toList(), (101L..125L).filter { opened().isRefused(copy(it)) })
        File(tmp.root, "refused_follow_lists_me.json").writeText("{\"lists\":[")
        assertEquals(copy(125), opened().settled(copy(125)))
    }
}
