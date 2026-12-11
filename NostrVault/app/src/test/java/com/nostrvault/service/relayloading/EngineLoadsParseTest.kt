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
    fun `filing fills only pubkeys not held yet`() {
        val other = "c".repeat(64)
        val held = mapOf(pk to listOf("wss://socket.example"))
        val lists = mapOf(
            pk to RelayLists(write = listOf("wss://engine.example"), read = null, dm = null),
            other to RelayLists(write = listOf("wss://new.example"), read = emptyList(), dm = null),
        )
        val out = EngineRelayLists.fillMissing(held, lists) { it.write }
        assertEquals(listOf("wss://socket.example"), out[pk]) // a socket's list (with its date) stays
        assertEquals(listOf("wss://new.example"), out[other])
        // Nothing new: the same map, so the StateFlow doesn't emit.
        assertSame(held, EngineRelayLists.fillMissing(held, lists) { it.read })
    }
}
