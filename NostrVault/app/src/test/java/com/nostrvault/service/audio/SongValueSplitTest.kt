package com.nostrvault.service.audio

import com.nostrvault.data.audio.BoostPlan
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Boosts and streaming sats follow a song's own split. The cases are shared with iPhone and Mac
 * (`SongValueSplitTests.swift`), so all pay the same sats.
 */
class SongValueSplitTest {
    @Serializable
    private data class Case(
        val name: String, val tags: List<List<String>>, val lud16: Map<String, String>, val sats: Long,
        val boost: Map<String, Long>, val streamHour: Map<String, Double>,
    )

    @Serializable
    private data class Cases(val author: String, val cases: List<Case>)

    private val all: Cases = Json.decodeFromString(
        javaClass.classLoader!!.getResource("song-split/song-split-cases.json")!!.readText(),
    )

    @Test
    fun boostsPayTheSharedCases() {
        assertTrue(all.cases.size > 20)
        for (c in all.cases) {
            val people = ValueRecipients.forSong(c.tags, all.author, c.lud16)
            assertEquals(c.name, c.boost, BoostPlan.payments(c.sats, people).associate { it.recipient.address to it.sats })
            for (sats in listOf(1, 7, 99, 100, 1_001, BoostPlan.MAX_SATS)) {
                assertTrue(c.name, BoostPlan.total(BoostPlan.payments(sats, people)) <= sats)
            }
        }
    }

    @Test
    fun streamingPaysTheSharedCases() {
        val settings = ValueStreamLedger.Settings(enabled = true, satsPerMinute = 10, capPerEpisode = 100_000, capPerDay = 100_000)
        for (c in all.cases) {
            val people = ValueRecipients.forSong(c.tags, all.author, c.lud16)
            var l = ValueStreamLedger()
            repeat(7_200) { l = l.accrue(0.5, settings, people, "s", "d", 0).first }
            assertEquals(c.name, c.streamHour.keys, l.owed.keys)
            for ((address, msat) in c.streamHour) assertEquals(c.name, msat, l.owed.getValue(address).msat.toDouble(), 2.0)
            assertTrue(c.name, l.owedTotal <= 600_000)
        }
    }

    private val author = "a".repeat(64)
    private val bea = "b".repeat(64)
    private val cal = "c".repeat(64)
    private val halves = listOf(listOf("zap", bea, "", "1"), listOf("zap", cal, "", "1"))

    @Test
    fun someoneWithNoAddressIsSaidAndNotPaid() {
        val people = ValueRecipients.forSong(halves, author, mapOf(bea to "bea@ln.example"), mapOf(bea to "Bea", cal to "Cal"))
        assertEquals("1 of 2 recipients can be paid; no lightning address found for Cal.", ValueRecipients.skippedLine(people))
        assertEquals(listOf("share under 1 sat", "no lightning address found"), people.map(ValueRecipients::skippedReason))
        assertEquals(listOf("Cal"), BoostPlan.skipped(people, BoostPlan.payments(100, people)).map { it.name })
        val node = ValueStreamLedger.Recipient(name = "Node", address = "03abcdef", split = 1, type = "node")
        assertEquals("needs keysend", ValueRecipients.skippedReason(node))
    }

    @Test
    fun anAddressThatLoadsLateIsPaidFromThenOn() {
        val now = ValueRecipients.forSong(halves, author, mapOf(bea to "bea@ln.example"))
        val later = ValueRecipients.forSong(halves, author, mapOf(bea to "bea@ln.example", cal to "cal@ln.example"))
        assertEquals(later, ValueRecipients.updated(now, later))
        assertEquals("a profile that dropped out changes nothing", later, ValueRecipients.updated(later, now))
    }

    /** The player only has the song's address: the split is remembered as the song is handed over. */
    @Test
    fun theSplitIsKeptAsWrittenForThePlayer() {
        fun song(d: String, zap: List<List<String>>) = NostrTrack.parse(
            36787, "e", author, 1, listOf(listOf("d", d), listOf("title", "T"), listOf("url", "https://cdn.example.com/s.mp3")) + zap,
        )!!
        val bad = listOf(listOf("zap", bea, "", "lots"), listOf("zap", cal, "", "1"))
        SongZapSplits.remember(song("one", bad))
        assertEquals(bad, SongZapSplits.tagsFor("36787:$author:one"))
        SongZapSplits.remember(song("one", emptyList()))
        assertEquals(emptyList<List<String>>(), SongZapSplits.tagsFor("36787:$author:one"))
    }

    /** A show's own key is never paid. */
    @Test
    fun showsKeepTheirOwnRule() {
        val show = "f".repeat(64)
        assertTrue(ValueRecipients.forNostrShow(show, listOf(show), mapOf(show to "show@ln.example")).isEmpty())
    }
}
