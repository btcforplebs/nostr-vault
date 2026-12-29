package com.nostrvault.service.audio

import com.nostrvault.data.podcast.PodcastValueRecipient
import com.nostrvault.service.LNURLPayResponse
import com.nostrvault.service.audio.ValueStreamLedger.Recipient
import com.nostrvault.service.audio.ValueStreamLedger.Settings
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Streaming sats (F4 design §4) and who gets paid (Tron M1). Twin of ValueStreamTests.swift. */
class ValueStreamTest {
    private val on = Settings(enabled = true, satsPerMinute = 10, capPerEpisode = 500, capPerDay = 2_000)
    private val alice = Recipient(name = "Alice", address = "alice@ln.example", split = 90)
    private val bob = Recipient(name = "Bob", address = "bob@ln.example", split = 10)
    private val node = Recipient(name = "Node", address = "03abcdef", split = 50, type = "node")
    private val app = Recipient(name = "App", address = "app@ln.example", split = 5, isFee = true)
    private val a = "alice@ln.example"

    private fun ValueStreamLedger.add(seconds: Double, s: Settings = on, episode: String = "e", day: String = "d", now: Long = 0) =
        accrue(seconds, s, listOf(alice), episode, day, now)

    @Test
    fun mediaClockCountsContentNotWallTime() {
        assertEquals("2x pays per episode minute", 1.0, ValueStreamLedger.contentSeconds(10.0, 11.0, 0.5, 2.0, true), 0.0)
        assertEquals("a seek counts nothing", 0.0, ValueStreamLedger.contentSeconds(10.0, 300.0, 0.5, 1.0, true), 0.0)
        assertEquals("paused counts nothing", 0.0, ValueStreamLedger.contentSeconds(10.0, 11.0, 1.0, 1.0, false), 0.0)
        assertEquals("back counts nothing", 0.0, ValueStreamLedger.contentSeconds(20.0, 10.0, 1.0, 1.0, true), 0.0)
    }

    @Test
    fun feeOffTheTopThenSplitsAndNodeShareIsDropped() {
        val s = ValueStreamLedger.shares(100_000.0, listOf(alice, bob, app))
        assertEquals(5_000.0, s["app@ln.example"]!!, 0.01)
        assertEquals(85_500.0, s[a]!!, 0.01)
        assertEquals(9_500.0, s["bob@ln.example"]!!, 0.01)
        val withNode = ValueStreamLedger.shares(100_000.0, listOf(alice, node))
        assertEquals(1, withNode.size)
        assertEquals("node's share isn't given to Alice", 64_285.71, withNode[a]!!, 0.1)
    }

    @Test
    fun accruesOnlyWhenOnAndSettlesInBatches() {
        var l = ValueStreamLedger().add(60.0, Settings()).first
        assertTrue("off by default", l.owed.isEmpty())
        l = l.add(4 * 60.0).first
        assertEquals(40_000L, l.owed[a]?.msat)
        assertTrue("40 sats is under the 50 floor", l.due(false, emptyMap()).isEmpty())
        assertEquals("an episode end pays what's owed", listOf(40_000L), l.due(true, emptyMap()).map { it.msat })
        assertTrue("never under the service minimum", l.due(true, mapOf(a to 100L)).isEmpty())
        l = l.add(60.0).first
        assertEquals(listOf(50_000L), l.due(false, emptyMap()).map { it.msat })
    }

    @Test
    fun shortTicksAddUpThroughTheCarry() {
        var l = ValueStreamLedger()
        // 10 sats/min = 166.67 msat/s; 0.001 s ticks are each well under one msat.
        repeat(60_000) { l = l.add(0.001).first }
        assertEquals(10_000.0, (l.owed[a]?.msat ?: 0).toDouble(), 2.0)
    }

    /** An hour of half-second ticks at 10 sats a minute. */
    private fun hour(vararg to: Recipient): Map<String, Long> {
        val uncapped = Settings(enabled = true, satsPerMinute = 10, capPerEpisode = 100_000, capPerDay = 100_000)
        var l = ValueStreamLedger()
        repeat(7_200) { l = l.accrue(0.5, uncapped, to.toList(), "e", "d", 0).first }
        return l.owed.mapValues { it.value.msat }
    }

    /** A 1% helper next to a 99% node got hundreds of sats instead of 6. */
    @Test
    fun anUnpayableShareIsNeverGivenToTheOthers() {
        val owed = hour(node.copy(split = 99), bob.copy(split = 1))
        assertEquals(setOf(bob.address), owed.keys)
        assertEquals(6_000.0, owed[bob.address]!!.toDouble(), 2.0)
    }

    /** Everyone keeps their own remainder, so a small share is neither lost nor topped up. */
    @Test
    fun aSmallShareAddsUpOverShortTicks() {
        val owed = hour(alice.copy(split = 99), bob.copy(split = 1))
        assertEquals(6_000.0, owed[bob.address]!!.toDouble(), 2.0)
        assertEquals(594_000.0, owed[a]!!.toDouble(), 2.0)
    }

    @Test
    fun inFlightIsNotPaidTwiceAndAFailureIsOwedAgain() {
        var l = ValueStreamLedger().add(6 * 60.0).first
        l = l.markInFlight(a, 60_000)
        assertTrue("in flight: never sent again", l.due(true, emptyMap()).isEmpty())
        l = l.failed(a, 60_000)
        assertEquals(listOf(60_000L), l.due(true, emptyMap()).map { it.msat })
        l = l.markInFlight(a, 60_000).settled(a, 60_000, feeSat = 2, episode = "e", day = "d")
        assertNull(l.owed[a])
        assertEquals("fees count toward the caps", 62L, l.paidPerEpisode["e"])
        assertEquals(62L, l.paidPerDay["d"])
    }

    @Test
    fun capsStopStreaming() {
        val l = ValueStreamLedger(paidPerEpisode = mapOf("e" to 499L))
        val (once, ok) = l.add(60.0)
        assertTrue(ok)
        assertFalse("500 per episode reached", once.add(60.0).second)
        val day = ValueStreamLedger(paidPerDay = mapOf("d" to 2_000L))
        val (after, dayOk) = day.add(60.0, episode = "x")
        assertFalse(dayOk)
        assertTrue(after.owed.isEmpty())
    }

    @Test
    fun feeCheckAndLeftovers() {
        assertFalse(ValueStreamLedger.feeTooHigh(100, 10))
        assertTrue(ValueStreamLedger.feeTooHigh(50, 6))
        val l = ValueStreamLedger().add(60.0, now = 1_000).first
        assertEquals(emptyList<String>(), l.dropOld(1_000 + 29 * 86_400L).second)
        assertEquals(listOf(a), l.dropOld(1_000 + 30 * 86_400L).second)
    }

    @Test
    fun commentIsCutToWhatTheServiceAllows() {
        assertNull(ValueStreamLedger.comment("S", "E", null))
        assertEquals("Stream ·", ValueStreamLedger.comment("S", "E", 8))
        assertEquals("Stream · S · E · via Nostr Vault", ValueStreamLedger.comment("S", "E", 255))
    }

    @Test
    fun ledgerRoundTripsAsJson() {
        val l = ValueStreamLedger().add(6 * 60.0).first.markInFlight(a, 10_000)
        val json = kotlinx.serialization.json.Json
        assertEquals(l, json.decodeFromString(ValueStreamLedger.serializer(), json.encodeToString(ValueStreamLedger.serializer(), l)))
    }

    @Test
    fun dayIsUtc() {
        assertEquals("2026-12-05", ValueStreamLedger.day(1_796_515_199)) // 23:59:59Z
        assertEquals("2026-12-06", ValueStreamLedger.day(1_796_515_200))
    }

    // ── Who (Tron M1) ──

    @Test
    fun nostrShowPaysVerifiedHostsNeverTheShowKey() {
        val show = "a".repeat(64)
        val host = "b".repeat(64)
        val unverified = "c".repeat(64)
        val r = ValueRecipients.forNostrShow(
            show, listOf(show, host), mapOf(show to "thief@ln.example", host to "host@ln.example", unverified to "x@ln.example"),
        )
        assertEquals(listOf("host@ln.example"), r.map { it.address })
        assertEquals(host, r.single().pubkey)
        assertTrue(ValueRecipients.forNostrShow(show, emptyList(), mapOf(show to "thief@ln.example")).isEmpty())
    }

    @Test
    fun feedRecipientsAndSkippedLine() {
        val value = listOf(
            PodcastValueRecipient(name = "Alice", type = "lnaddress", address = a, split = 50),
            PodcastValueRecipient(name = "Bob", type = "node", address = "03ab", split = 50),
        )
        val r = ValueRecipients.forFeed(value)
        assertEquals(listOf(a), r.filter { it.payable }.map { it.address })
        assertEquals("1 of 2 recipients can be paid; Bob needs keysend.", ValueRecipients.skippedLine(r))
        assertEquals(listOf("me@ln.example"), ValueRecipients.forSong("me@ln.example").map { it.address })
        assertTrue(ValueRecipients.forSong(null).isEmpty())
    }

    // ── Payer checks ──

    @Test
    fun payerRefusesOutOfRangeAmountsAndWrongInvoices() {
        val pay = LNURLPayResponse(callback = "https://ln.example/cb", maxSendable = 100_000, minSendable = 10_000, metadata = "[]", tag = "payRequest")
        assertEquals("below the minimum", ValueStreamPayer.amountProblem(pay, 9_000))
        assertEquals("above the maximum", ValueStreamPayer.amountProblem(pay, 101_000))
        assertNull(ValueStreamPayer.amountProblem(pay, 50_000))
        assertFalse("unreadable invoice", ValueStreamPayer.invoiceMatches("lnbc1garbage", 50_000))
        val err = ValueStreamPayer.outcome(com.nostrvault.service.NWCNotSentException("x"))
        assertEquals(ValueStreamPayer.Outcome.NotNow("not paid"), err)
        assertEquals(ValueStreamPayer.Outcome.MayStillSettle, ValueStreamPayer.outcome(IllegalStateException("socket closed")))
    }

    /** The invoice check runs before paying (as Apple's source-order test). */
    @Test
    fun settleChecksTheInvoiceBeforeItPays() {
        val text = java.io.File("src/main/java/com/nostrvault/service/audio/ValueStreamPayer.kt").readText()
        val check = text.indexOf("if (!invoiceMatches(bolt11, msat))")
        val pay = text.indexOf("pay(bolt11)")
        assertTrue(check in 0 until pay)
    }
}
