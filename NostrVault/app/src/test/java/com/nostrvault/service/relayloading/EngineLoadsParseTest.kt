package com.nostrvault.service.relayloading

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

class EngineLoadsParseTest {
    private val id = "a".repeat(64)
    private val pk = "b".repeat(64)

    @Test
    fun `a load answer keeps counts, unreached and events`() {
        val text = """{"stored":3,"done":false,"relays":5,"unreached":["$pk"],"events":[{"id":"$id","pubkey":"$pk","kind":1,"created_at":1700000000,"tags":[["e","$id"]],"content":"gm 🌅","sig":"00"}]}"""
        val res = EngineLoads.parseLoad(text)!!
        assertEquals(3, res.stored)
        assertEquals(false, res.done)
        assertEquals(5, res.relays)
        assertEquals(listOf(pk), res.unreached)
        val note = res.events.single().toFeedNote()!!
        assertEquals(id, note.id)
        assertEquals("gm 🌅", note.content)
        assertEquals(1, note.kind)
    }

    @Test
    fun `an answer with nothing in it is done and empty`() {
        val res = EngineLoads.parseLoad("""{"stored":0,"done":true,"relays":0}""")!!
        assertTrue(res.done)
        assertTrue(res.events.isEmpty())
        assertTrue(res.unreached.isEmpty())
    }

    @Test
    fun `an error answer is null so the caller keeps its old path`() {
        assertNull(EngineLoads.parseLoad("""{"error":"relay not running"}"""))
        assertNull(EngineLoads.parseLoad("not json"))
        assertNull(EngineLoads.parseLists("""{"error":"bad pubkey list"}"""))
    }

    @Test
    fun `relay lists keep null apart from an empty list`() {
        val lists = EngineLoads.parseLists("""{"$pk":{"write":["wss://w.example"],"read":[],"dm":null}}""")!!
        val l = lists.getValue(pk)
        assertEquals(listOf("wss://w.example"), l.write)
        assertEquals(emptyList<String>(), l.read)
        assertNull(l.dm)
    }

    @Test
    fun `filing refreshes held lists except a dated socket list`() {
        val other = "c".repeat(64)
        val dated = "d".repeat(64)
        val held = mapOf(pk to listOf("wss://old.example"), dated to listOf("wss://socket.example"))
        val lists = mapOf(
            pk to RelayLists(write = listOf("wss://engine.example"), read = null, dm = null),
            other to RelayLists(write = listOf("wss://new.example"), read = emptyList(), dm = null),
            dated to RelayLists(write = listOf("wss://engine2.example"), read = null, dm = null),
        )
        val out = EngineRelayLists.merge(held, lists, { it == dated }) { it.write }
        assertEquals(listOf("wss://engine.example"), out[pk]) // a list saved long ago is refreshed
        assertEquals(listOf("wss://new.example"), out[other])
        assertEquals(listOf("wss://socket.example"), out[dated]) // a dated socket list stays
        // Nothing new: the same map, so the StateFlow doesn't emit.
        assertSame(held, EngineRelayLists.merge(held, lists, { false }) { it.read })
        assertSame(out, EngineRelayLists.merge(out, lists, { it == dated }) { it.write })
    }

    @Test
    fun `a profile answer says where each relay is`() {
        val res = EngineLoads.parseLoad("""{"stored":3,"done":false,"relays":3,"floor":1700000000,"cursors":[{"relay":"wss://a","until":1700000000,"done":false},{"relay":"wss://b","done":true},{"relay":"wss://c"},{"until":5},7]}""")!!
        assertEquals(1_700_000_000L, res.floor)
        assertEquals(listOf(
            EngineCursor("wss://a", 1_700_000_000, false), EngineCursor("wss://b", Long.MAX_VALUE, true), EngineCursor("wss://c", Long.MAX_VALUE, false),
        ), res.cursors)
    }

    @Test
    fun `an older engine names no floor and no relays`() {
        val res = EngineLoads.parseLoad("""{"stored":3,"done":false,"relays":3}""")!!
        assertNull(res.floor)
        assertTrue(res.cursors.isEmpty())
        assertNull(EngineLoads.parseLoad("""{"stored":0,"done":false,"relays":1,"floor":0}""")!!.floor)
    }

    @Test
    fun `one page at a time owns a person's scroll`() {
        val (one, two) = Any() to Any()
        val who = "e".repeat(64)
        val first = EngineProfileTurns.until(who, one, null, 100)
        assertEquals(first, EngineProfileTurns.until(who, one, first, 200))
        val other = EngineProfileTurns.until(who, two, null, 100)
        assertTrue(other > first) // the engine starts over only for a newer one
        assertTrue(EngineProfileTurns.until(who, one, first, 100) > other)
    }
}
