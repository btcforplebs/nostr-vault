package com.nostrvault.ui.components

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** A chat's pages, and when it follows what arrives: the same rules for private and group chats. */
class ChatPagesTest {
    private data class M(val id: String, val at: Long, val mine: Boolean = false)
    private val rows = ChatRows<M>({ it.id }, { it.at }, { it.mine })
    private fun chat(n: Int) = (1..n).map { M("m$it", it.toLong()) }
    private fun drawn(items: List<M>, w: ChatWindow) = items.subList(w.start(items, rows), items.size)

    @Test fun `a long chat opens with its newest page only`() {
        assertEquals(50, drawn(chat(2_000), ChatWindow()).size)
        assertEquals("m2000", drawn(chat(2_000), ChatWindow()).last().id)
        assertEquals(7, drawn(chat(7), ChatWindow()).size)
    }

    @Test fun `scrolling up adds a page at the top, until the first message`() {
        val items = chat(120)
        var w = ChatWindow().older(items, rows)
        assertEquals("m21", drawn(items, w).first().id)
        w = w.older(items, rows)
        assertEquals("m1", drawn(items, w).first().id)
        assertEquals(0, w.start(items, rows))
    }

    @Test fun `messages that arrive don't push out what the reader is on`() {
        val items = chat(120)
        val w = ChatWindow().older(items, rows)
        assertEquals("m21", drawn(chat(400), w).first().id)
        val older = (1..100).map { M("old$it", 0) }
        assertEquals("m21", drawn(older + items, w).first().id)
        assertEquals("the message it held was deleted", "m22", drawn(items.filter { it.id != "m21" }, w).first().id)
    }

    @Test fun `an old message found by search or quoted is drawn, with a few before it`() {
        val items = chat(2_000)
        val w = ChatWindow().upTo(items, rows, "m300")!!
        assertEquals("m290", drawn(items, w).first().id)
        assertEquals("already drawn", w, w.upTo(items, rows, "m1990"))
        assertNull(ChatWindow().upTo(items, rows, "nowhere"))
    }

    @Test fun `at the end, every message of a burst keeps it at the end`() {
        val place = ChatPlace()
        assertTrue(place.update(chat(100), rows))
        for (n in 101..105) assertTrue("message $n", place.update(chat(n), rows))
        assertTrue(place.update(chat(110), rows))
        assertFalse(place.hasNew)
    }

    @Test fun `reading older ones, a new message moves nothing and offers the way down`() {
        val place = ChatPlace()
        place.update(chat(100), rows)
        place.moved(toEnd = false)
        assertFalse(place.update(chat(101), rows))
        assertTrue(place.hasNew)
        place.moved(toEnd = true)
        assertFalse(place.hasNew)
    }

    @Test fun `older messages, and a delete, are not new`() {
        val place = ChatPlace()
        place.update(chat(100), rows)
        place.moved(toEnd = false)
        assertFalse(place.update(listOf(M("old", 0)) + chat(100), rows))
        assertFalse(place.update(chat(99), rows))
        assertFalse(place.hasNew)
    }

    @Test fun `your own message goes to the end from anywhere, an old one of yours doesn't`() {
        val place = ChatPlace()
        place.update(chat(100) + M("mine", 101, mine = true), rows)
        place.moved(toEnd = false)
        assertFalse(place.update(listOf(M("mineOld", 0, mine = true)) + chat(100) + M("mine", 101, mine = true), rows))
        assertTrue(place.update(chat(100) + M("mine", 101, mine = true) + M("mine2", 101, mine = true), rows))
        assertTrue(place.atEnd)
    }

    @Test fun `a tapped search result is taken once, by its own chat`() {
        ChatOpenAt.set("alice", "m5")
        assertNull(ChatOpenAt.take("bob"))
        ChatOpenAt.set("alice", "m5")
        assertEquals("m5", ChatOpenAt.take("alice"))
        assertNull(ChatOpenAt.take("alice"))
    }
}
