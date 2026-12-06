package com.nostrvault.service.audio

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** gruuv fit item 5: follows' kind 30315 music status, from live samples (2026-12-06). */
class NostrNowPlayingTest {
    private val now = 1_796_554_800L
    private fun status(pk: String, at: Long, text: String, exp: Long? = null, id: String = "$pk$at", d: String = "music") =
        NostrNowPlaying.parse(30315, id, pk, at, listOfNotNull(listOf("d", d), exp?.let { listOf("expiration", "$it") }, listOf("client", "Amethyst")), text)

    @Test
    fun amethystSample() {
        val s = status("EB7B", 1_796_554_787, "Negoro Angin (Remix) - Risky Fvnky V2", exp = 1_796_555_332)!!
        assertEquals("eb7b", s.pubkey)
        assertEquals("Negoro Angin (Remix) - Risky Fvnky V2", s.text)
        assertEquals(1_796_555_332L, s.expiresAt)
        assertNull(status("a", 1, "  "))
        assertNull(status("a", 1, "x", d = "general"))
        assertTrue(NostrNowPlaying.filter(listOf("a"), now).contains(""""#d":["music"],"since":${now - 6 * 3600}"""))
    }

    @Test
    fun onlyTheNewestLiveStatusPerPerson() {
        val list = listOfNotNull(
            status("a", now - 60, "A new", exp = now + 300), status("a", now - 600, "A old", exp = now + 900),
            status("b", now - 30, "B stopped", exp = now - 1), status("b", now - 900, "B older", exp = now + 900),
            status("c", now - 3 * 3600, "C no expiry, stale"), status("d", now - 3600, "D no expiry, fresh"),
        )
        assertEquals(listOf("A new", "D no expiry, fresh"), NostrNowPlaying.current(list, now).map { it.text })
    }
}
