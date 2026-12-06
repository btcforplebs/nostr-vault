package com.nostrvault.service.audio

import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** gruuv fit item 1 + 6: a bulk uploader no longer crowds everyone out of the 500 cap; silent follows fall back. */
class NostrMusicFetchTest {
    private fun ev(id: String, pubkey: String, at: Long) = buildJsonObject { put("id", id); put("pubkey", pubkey); put("created_at", at) }

    /** A relay answering like a real one: newest first, `until` inclusive, at most `limit`. */
    private fun relay(events: List<JsonObject>): suspend (String) -> List<JsonObject> = { raw ->
        val f = Json.parseToJsonElement(raw).jsonObject
        val until = (f["until"] as? JsonPrimitive)?.longOrNull ?: Long.MAX_VALUE
        events.filter { it["created_at"]!!.jsonPrimitive.long <= until }
            .sortedByDescending { it["created_at"]!!.jsonPrimitive.long }.take(f["limit"]!!.jsonPrimitive.int)
    }

    @Test
    fun bulkUploaderDoesNotCrowdOutOlderSongs() = runTest {
        val bulk = (1..1191).map { ev("j$it", "jay", 10_000L + it) }   // Jay's newest bulk upload
        val dawn = (1..15).map { ev("d$it", "dawn", 100L + it) }       // older, behind 500 of Jay's
        var asks = 0
        val got = NostrMusicFetch.paged(listOf(36787), listOf("jay", "dawn")) { asks++; relay(bulk + dawn)(it) }
        assertEquals(1206, got.size)
        assertEquals(15, got.count { it["pubkey"]!!.jsonPrimitive.content == "dawn" })
        assertEquals(3, asks)
    }

    @Test
    fun stopsAtMaxPagesAndWhenAPageBringsNothingNew() = runTest {
        val same = (1..500).map { ev("s$it", "a", 50L) }               // a full page all at one second
        var asks = 0
        assertEquals(500, NostrMusicFetch.paged(listOf(36787), listOf("a")) { asks++; relay(same)(it) }.size)
        assertEquals(2, asks)
        val many = (1..10_000).map { ev("m$it", "a", it.toLong()) }
        asks = 0
        assertEquals(NostrMusicFetch.MAX_PAGES, run { NostrMusicFetch.paged(listOf(36787), listOf("a")) { asks++; relay(many)(it) }; asks })
    }

    @Test
    fun onlyFollowsWithNoSongsAreAskedOnTheFallbackRelay() {
        val got = listOf(ev("1", "AA", 1), ev("2", "bb", 2))
        assertEquals(listOf("weev"), NostrMusicFetch.silentAuthors(listOf("aa", "bb", "weev"), got))
        assertTrue(NostrMusicFetch.filter(listOf(36787), listOf("weev"), 500, 9).contains(""""authors":["weev"]"""))
        assertTrue(NostrMusicFetch.filter(listOf(36787), listOf("weev"), 500, 9).endsWith(""""until":9}"""))
    }
}
