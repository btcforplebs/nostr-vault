package com.nostrvault.data.audio

import com.nostrvault.service.NWCNotSentException
import com.nostrvault.service.NWCTimeoutException
import com.nostrvault.service.audio.BoostSender
import com.nostrvault.service.audio.ValueRecipients
import com.nostrvault.service.audio.ValueStreamLedger.Recipient
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Boosts (F4 design §4e): the split, zap-or-comment and the comment text. Twin of BoostPlanTests.swift. */
class BoostPlanTest {
    private val key = "b".repeat(64)

    @Test
    fun splitRoundsDownAndSkipsKeysendAndDust() {
        val alice = Recipient(name = "Alice", address = "alice@ln.example", split = 90)
        val bob = Recipient(name = "Bob", address = "bob@ln.example", split = 10)
        val node = Recipient(name = "Node", address = "03ab", split = 50, type = "node")
        val app = Recipient(name = "App", address = "app@ln.example", split = 5, isFee = true)
        val p = BoostPlan.payments(1_000, listOf(alice, bob, node, app))
        assertEquals(listOf("alice@ln.example", "bob@ln.example", "app@ln.example"), p.map { it.recipient.address })
        assertEquals(listOf(570L, 63L, 50L), p.map { it.sats })
        assertEquals(683L, BoostPlan.total(p))
        assertEquals(listOf("03ab"), BoostPlan.skipped(listOf(alice, bob, node, app), p).map { it.address })
        val dust = BoostPlan.payments(5, listOf(alice, Recipient(address = "tiny@ln.example", split = 1)))
        assertEquals("a share under 1 sat isn't sent", listOf("alice@ln.example"), dust.map { it.recipient.address })
        assertTrue(BoostPlan.payments(0, listOf(alice)).isEmpty())
    }

    @Test
    fun zapsOnlyWhenTheServiceTakesZapsAndTheKeyIsKnown() {
        val host = Recipient(address = "host@ln.example", split = 1, pubkey = key)
        assertTrue(BoostPlan.zaps(host, true))
        assertFalse(BoostPlan.zaps(host, null))
        assertFalse(BoostPlan.zaps(host, false))
        assertFalse("an RSS value recipient has no key to name in p", BoostPlan.zaps(Recipient(address = "feed@ln.example", split = 1), true))
    }

    @Test
    fun commentCarriesTimeEpisodeAndMessageCutToTheLimit() {
        assertEquals("12:34", BoostPlan.timestamp(754.0))
        assertEquals("1:02:03", BoostPlan.timestamp(3_723.0))
        assertEquals("0:00", BoostPlan.timestamp(Double.NaN))
        assertEquals("Boost @12:34 · Ep 1: great show", BoostPlan.comment(754.0, "Ep 1", "  great show ", 255))
        assertEquals("Boost @12:34 · Ep 1", BoostPlan.comment(754.0, "Ep 1", "", 255))
        assertEquals("Boost @12:34", BoostPlan.comment(754.0, "Ep 1", "hi", 12))
        assertNull(BoostPlan.comment(754.0, "Ep 1", "hi", 0))
    }

    @Test
    fun nostrShowAndSongRecipientsCarryTheirKey() {
        val show = "a".repeat(64)
        val r = ValueRecipients.forNostrShow(show, listOf(key), mapOf(key to "host@ln.example"))
        assertEquals(key, r.first().pubkey)
        assertEquals(key, ValueRecipients.forSong("me@ln.example", key).first().pubkey)
    }

    /** A wallet error refused before paying is "not paid"; anything else may still settle and is never resent. */
    @Test
    fun walletErrorsSortIntoNotPaidAndMayStillSettle() {
        assertTrue(BoostSender.outcome(NWCNotSentException("x")) is BoostSender.Result.Failed)
        assertEquals(BoostSender.Result.MayStillSettle, BoostSender.outcome(NWCTimeoutException()))
        assertEquals(BoostSender.Result.MayStillSettle, BoostSender.outcome(IllegalStateException("socket closed")))
    }

    /** 0 sent the preset, 5,000,000 was cut to a million and "1.5" became 15. */
    @Test
    fun aTypedAmountIsSentAsTypedOrNotAtAll() {
        assertEquals(500L, BoostPlan.amount("", 500))
        assertEquals(2_100L, BoostPlan.amount("2100", 500))
        assertEquals(2_100L, BoostPlan.amount("2,100", 500))
        assertEquals("Arabic digits", 21L, BoostPlan.amount("\u0662\u0661", 500))
        for (typed in listOf("0", "5000000", "1.5", "1\u066B000", "abc", "9".repeat(20))) assertEquals(typed, 0L, BoostPlan.amount(typed, 500))
    }
}
