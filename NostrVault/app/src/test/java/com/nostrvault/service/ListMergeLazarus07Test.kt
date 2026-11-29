package com.nostrvault.service

import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Base64

/**
 * Merge against the Lazarus 0.7 review (RESEARCH/NV_LAZARUS_07_GAPS_2026_11_29.md, Logen 2026-11-29). Twin of web
 * test/list-merge-lazarus-07.test.mjs and Apple ListVersionMergeLazarus07Tests.swift:
 *  2  an unread private part at H or N keeps the entry out, on short and relay lists too
 *  4A the list now keeps its form; only entries coming back go private
 *  3A no 10050 (single-version restore); 10006 counted like follows and mutes; Vault extras kept
 */
class ListMergeLazarus07Test {
    private val me = "f".repeat(64)
    private var serial = 0

    private fun p(n: Int) = n.toString(16).padStart(64, '0')

    private fun ev(kind: Int, tags: List<List<String>>, at: Long, content: String = ""): ListVersion {
        serial++
        return ListVersion("id%04d".format(serial), me, kind, at, tags, content)
    }

    private fun enc(tags: List<List<String>>): String =
        "c:" + Base64.getEncoder().encodeToString(JsonArray(tags.map { t -> JsonArray(t.map(::JsonPrimitive)) }).toString().toByteArray())

    private val open = ListVersionMerge.Opener.With { c ->
        require(c.startsWith("c:")) { "not ciphertext" }
        String(Base64.getDecoder().decode(c.removePrefix("c:")))
    }

    private suspend fun opened(v: ListVersion) = ListVersionMerge.openVersion(v, open)
    private fun mutes(ns: List<Int>) = ns.map { listOf("p", p(it)) }
    private fun relays(ns: List<Int>) = ns.map { listOf("relay", "wss://r$it.example") }
    private fun List<ListVersionMerge.Row>.of(value: String) = first { it.tag[1] == value }

    @Test
    fun `2 short list, N unread - stays out, unticked`() = runTest {
        val h = opened(ev(10000, mutes((1..5).toList()), 10))
        val n = opened(ev(10000, mutes((1..4).toList()), 20, "garbage"))
        val cur = opened(ev(10000, mutes((1..4).toList()), 30))
        val r = ListVersionMerge.buildMerge(cur, listOf(h), listOf(cur, n, h)).of(p(5))
        assertEquals(ListVersionMerge.Status.UNSURE, r.status); assertFalse(r.ticked)
    }

    @Test
    fun `2 relay list, H or N unread - stays out, unticked`() = runTest {
        val h = opened(ev(10007, relays((1..3).toList()), 10))
        val n = opened(ev(10007, relays((2..3).toList()), 20, "garbage"))
        val cur = opened(ev(10007, relays((2..3).toList()), 30))
        val r = ListVersionMerge.buildMerge(cur, listOf(h), listOf(cur, n, h)).of("wss://r1.example")
        assertEquals(ListVersionMerge.Status.UNSURE, r.status); assertFalse(r.ticked)
        val h2 = opened(ev(10007, relays((1..3).toList()), 10, "garbage"))
        val cur2 = opened(ev(10007, relays((2..3).toList()), 20))
        val r2 = ListVersionMerge.buildMerge(cur2, listOf(h2), listOf(cur2, h2)).of("wss://r1.example")
        assertEquals(ListVersionMerge.Status.UNSURE, r2.status); assertFalse(r2.ticked)
        // Both read: still ticked, as before.
        val h3 = opened(ev(10007, relays((1..3).toList()), 10))
        val cur3 = opened(ev(10007, relays((2..3).toList()), 20))
        assertTrue(ListVersionMerge.buildMerge(cur3, listOf(h3), listOf(cur3, h3)).of("wss://r1.example").ticked)
    }

    @Test
    fun `4A public now stays public, private now stays private`() = runTest {
        val old = opened(ev(10000, mutes(listOf(2)), 10, enc(mutes(listOf(1)))))
        val cur = opened(ev(10000, mutes(listOf(1)), 20, enc(mutes(listOf(2)))))
        val rows = ListVersionMerge.buildMerge(cur, listOf(old), listOf(cur, old))
        assertFalse(rows.of(p(1)).private)
        assertTrue(rows.of(p(2)).private)
        val (tags, privateTags) = ListVersionMerge.mergedTags(rows, cur)
        assertEquals(mutes(listOf(1)), tags); assertEquals(mutes(listOf(2)), privateTags)
    }

    @Test
    fun `4A a returning entry private in any version comes back private`() = runTest {
        val v1 = opened(ev(10000, mutes(listOf(1, 5)), 10))
        val v2 = opened(ev(10000, mutes(listOf(1)), 20, enc(mutes(listOf(5)))))
        val cur = opened(ev(10000, emptyList(), 30))
        assertTrue(ListVersionMerge.buildMerge(cur, listOf(v1), listOf(cur, v2, v1)).of(p(5)).private)
    }

    @Test
    fun `3A merge kinds - no 10050, the spec's four and the Vault extras`() {
        assertNull(ListVersionMerge.mergeKind(10050))
        assertNull(ListVersionMerge.mergeKind(10002))
        for (k in listOf(3, 10000, 10003, 10006, 10063, 10007, 10015, 10001, 10004, 10030)) {
            assertTrue("$k merges", ListVersionMerge.mergeKind(k) != null)
        }
    }

    @Test
    fun `3A blocked relays count like mutes - a deliberate unblock of 10 or more stays out`() = runTest {
        val h = opened(ev(10006, relays((1..12).toList()), 10))
        val cur = opened(ev(10006, relays((2..12).toList()), 20))
        val r = ListVersionMerge.buildMerge(cur, listOf(h), listOf(cur, h)).of("wss://r1.example")
        assertEquals(ListVersionMerge.Status.REMOVED, r.status); assertFalse(r.ticked)
        // Under 10 still comes back ticked (the under-10 rule is unchanged).
        val s1 = opened(ev(10006, relays((1..4).toList()), 10))
        val s2 = opened(ev(10006, relays((2..4).toList()), 20))
        assertTrue(ListVersionMerge.buildMerge(s2, listOf(s1), listOf(s2, s1)).of("wss://r1.example").ticked)
    }
}
