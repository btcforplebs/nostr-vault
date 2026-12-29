package com.nostrvault.data.model

import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** What the live rings keep between rounds. Twin of iOS `WotLiveBookTests`. */
class WotLiveBookTest {
    private val now = 1_798_030_000L
    private val host = "a".repeat(64)
    private val service = "b".repeat(64)
    private val stranger = "c".repeat(64)

    private fun stream(d: String = "s", status: String = "live", at: Long = now, ends: Long? = null, host: String = this.host) =
        WotLiveEvent("$d-$at-$status", service, at,
            listOf(listOf("d", d), listOf("status", status), listOf("p", host, "", "Host")) + listOfNotNull(ends?.let { listOf("ends", "$it") }))

    private fun WotLiveBook.on(at: Long = now) = onAir(setOf(host), at).map { it.identifier }

    @Test fun anEndedStreamBeatsAnOlderLiveOneInAnyOrder() {
        val events = listOf(stream(at = now - 60), stream(status = "ended", at = now - 10))
        for (order in listOf(events, events.reversed())) {
            val book = WotLiveBook()
            order.forEach { book.take(it, now) }
            assertEquals(emptyList<String>(), book.on())
            assertEquals("the ended one is kept, so a slow relay can't bring it back", 1, book.streamEvents.size)
        }
    }

    @Test fun onlyHostsOnYourWebAreOnAir() {
        val book = WotLiveBook()
        book.take(stream(), now)
        book.take(stream("x", host = stranger), now)
        assertEquals(listOf("s"), book.on())
    }

    @Test fun timeEndsASavedStream() {
        val book = WotLiveBook()
        book.take(stream(ends = now + 300), now)
        assertEquals(1, book.on().size)
        assertEquals("past its own end", 0, book.on(now + 301).size)
        val silent = WotLiveBook()
        silent.take(stream(), now)
        assertEquals("an hour with no word", 0, silent.on(now + LiveStream.STALE_AFTER_SECONDS + 1).size)
        silent.beginRound(now + LiveStream.STALE_AFTER_SECONDS + 61)
        assertTrue(silent.streamEvents.isEmpty())
    }

    @Test fun aStreamNoRelayHasAnyMoreGoesOnlyWhenAllAnswered() {
        val book = WotLiveBook()
        book.take(stream(), now)
        book.beginRound(now + 90); book.endRound(everyRelayAnswered = false)
        assertEquals("the relay that failed may be the one that has it", 1, book.on().size)
        book.beginRound(now + 180)
        assertFalse("the same event is no news", book.take(stream(), now + 180))
        book.endRound(everyRelayAnswered = true)
        assertEquals("but it was heard", 1, book.on().size)
        book.beginRound(now + 270); book.endRound(everyRelayAnswered = true)
        assertEquals(0, book.on().size)
    }

    @Test fun anEventFromTheFutureIsNotTaken() {
        val book = WotLiveBook()
        assertFalse(book.take(stream(at = now + 3_600), now))
        assertTrue(book.streamEvents.isEmpty())
    }

    @Test fun roomsGoWhenEmptyOffTheListOrOld() {
        val book = WotLiveBook()
        fun names(at: Long = now) = book.freshRooms(at).map { it.first }
        book.setRoom("a", listOf("11111111"), now)
        book.setRoom("b", listOf("11111111", "22222222"), now)
        book.setRoom("c", listOf("33333333"), now)
        assertEquals("fullest first", listOf("b", "a", "c"), names())
        book.setRoom("a", emptyList(), now)
        assertEquals(listOf("b", "c"), names())
        book.keepRooms(setOf("b"))
        assertEquals(listOf("b"), names())
        assertTrue(names(now + WotLiveBook.ROOM_FRESH + 1).isEmpty())
    }

    @Test fun diskKeepsOnlyWhoIsLiveOnYourWeb() {
        val book = WotLiveBook()
        book.take(stream(), now)
        book.take(stream("over", status = "ended"), now)
        book.take(stream("x", host = stranger), now)
        book.setRoom("a", listOf("11111111"), now)
        val back = Json.decodeFromString<WotLiveBook>(Json.encodeToString(book.toSave(setOf(host), now)))
        assertEquals(listOf(stream().id), back.streamEvents.map { it.id })
        assertEquals(listOf("a"), back.freshRooms(now).map { it.first })
        assertEquals("saving changes nothing kept in memory", 3, book.streamEvents.size)
        assertTrue("and it takes new ones", back.take(stream("n"), now))
    }
}
