package com.nostrvault.service

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import org.junit.Assert.assertEquals
import org.junit.Test

class FeedAuthorChunksTest {
    private fun filter(n: Int) =
        "{\"kinds\":[1,6],\"authors\":[${(0 until n).joinToString(",") { "\"a$it\"" }}],\"since\":100,\"limit\":500}"

    @Test
    fun `a short list stays one filter`() {
        val f = filter(100)
        assertEquals(listOf(f), FeedAuthorChunks.split(f))
        val global = "{\"kinds\":[1],\"limit\":500}"
        assertEquals(listOf(global), FeedAuthorChunks.split(global))
    }

    /** 1,066 follows (Logen's list, 2026-12-10) go out as 11 filters of at most 100, nobody lost. */
    @Test
    fun `a long list splits into filters of 100 keeping every other field`() {
        val parts = FeedAuthorChunks.split(filter(1066))
        assertEquals(11, parts.size)
        val objs = parts.map { Json.parseToJsonElement(it).jsonObject }
        assertEquals(List(10) { 100 } + 66, objs.map { it["authors"]!!.jsonArray.size })
        assertEquals((0 until 1066).map { "a$it" }, objs.flatMap { o -> o["authors"]!!.jsonArray.map { it.jsonPrimitive.content } })
        objs.forEach {
            assertEquals(100L, it["since"]!!.jsonPrimitive.long)
            assertEquals(500L, it["limit"]!!.jsonPrimitive.long)
            assertEquals(2, it["kinds"]!!.jsonArray.size)
        }
        assertEquals((0 until 100).map { "a$it" }, FeedAuthorChunks.authorsOf(parts[0]))
    }

    @Test
    fun `splitAll splits each filter and keeps unscoped ones`() {
        val out = FeedAuthorChunks.splitAll(listOf(filter(250), "{\"kinds\":[1]}"))
        assertEquals(4, out.size)
        assertEquals("{\"kinds\":[1]}", out.last())
        assertEquals(emptyList<String>(), FeedAuthorChunks.authorsOf(out.last()))
    }
}
