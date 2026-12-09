package com.nostrvault.data.audio

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** NIP-57 Appendix G zap splits on songs (Music tab check 2026-12-07 fix 10). */
class ZapSplitsTest {
    private val a = "aa".repeat(32)
    private val b = "bb".repeat(32)
    private val c = "cc".repeat(32)

    @Test fun weightsAreReadAndSummed() {
        val s = ZapSplits.parse(listOf(listOf("zap", a, "wss://r1", "6"), listOf("zap", b, "wss://r2", "3"), listOf("zap", c, "", "1")))
        assertEquals(listOf(6.0, 3.0, 1.0), s.map { it.weight })
        assertEquals("wss://r1", s[0].relay)
        assertNull("not a relay", s[2].relay)
        assertEquals(listOf(60, 30, 10), ZapSplits.shares(s, 100).map { it.sats })
    }

    @Test fun noWeightsSplitsEqually() {
        val s = ZapSplits.parse(listOf(listOf("zap", a), listOf("zap", b, "wss://r")))
        assertEquals(listOf(1.0, 1.0), s.map { it.weight })
    }

    @Test fun partialWeightsLeaveTheUnweightedOut() {
        val s = ZapSplits.parse(listOf(listOf("zap", a, "wss://r", "2"), listOf("zap", b, "wss://r")))
        assertEquals(listOf(a), s.map { it.pubkey })
    }

    @Test fun badKeysAndZeroWeightsAreDroppedAndRepeatsMerged() {
        val s = ZapSplits.parse(listOf(listOf("zap", "npub1xyz"), listOf("zap", a.uppercase(), "", "1"), listOf("zap", a, "wss://r", "2"),
            listOf("zap", b, "", "0"), listOf("p", c)))
        assertEquals(listOf(a), s.map { it.pubkey })
        assertEquals(3.0, s[0].weight, 0.0)
        assertEquals("wss://r", s[0].relay)
        assertTrue(ZapSplits.parse(listOf(listOf("p", a))).isEmpty())
    }

    @Test fun sharesAlwaysAddUpToTheZap() {
        val s = listOf(ZapSplit(a, null, 1.0), ZapSplit(b, null, 1.0), ZapSplit(c, null, 1.0))
        val shares = ZapSplits.shares(s, 21)
        assertEquals(listOf(7, 7, 7), shares.map { it.sats })
        val odd = ZapSplits.shares(s, 22)
        assertEquals(22, odd.sumOf { it.sats })
        assertEquals("the leftover sat goes to the earlier tag", listOf(8, 7, 7), odd.map { it.sats })
        assertEquals(listOf(1, 0), ZapSplits.shares(listOf(ZapSplit(a, null, 9.0), ZapSplit(b, null, 1.0)), 1).map { it.sats })
        assertEquals("33.3%", ZapSplits.percentLabel(shares[0].percent))
        assertEquals("60%", ZapSplits.percentLabel(60.0))
    }

    @Test fun theDraftNeedsKeysAndWeights() {
        val decode = { n: String -> if (n == "npub1me") a else null }
        val (ok, none) = ZapSplits.fromDraft(listOf(ZapSplits.DraftRow("npub1me", "2"), ZapSplits.DraftRow(b, "1"),
            ZapSplits.DraftRow("", "1"), ZapSplits.DraftRow("nostr:npub1me", "1")), decode)
        assertNull(none)
        assertEquals(listOf(a to 3.0, b to 1.0), ok.map { it.pubkey to it.weight })
        assertEquals("\"bob\" isn't an npub.", ZapSplits.fromDraft(listOf(ZapSplits.DraftRow("bob", "1")), decode).second)
        assertEquals("Each payee needs a weight above 0.", ZapSplits.fromDraft(listOf(ZapSplits.DraftRow(b, "0")), decode).second)
    }

    @Test fun `a huge weight can't overflow the split into 1 sat each`() {
        val p1 = "1".repeat(64); val p2 = "2".repeat(64)
        val splits = ZapSplits.parse(listOf(listOf("zap", p1, "", "1e308"), listOf("zap", p2, "", "1e308"), listOf("zap", "3".repeat(64), "", "1")))
        // The absurd weights are unreadable, so they count as 0 and only the sane payee is paid.
        assertEquals(listOf("3".repeat(64)), splits.map { it.pubkey })
        assertEquals(listOf(1000), ZapSplits.shares(splits, 1000).map { it.sats })
        assertEquals(emptyList<ZapSplits.Share>(), ZapSplits.shares(listOf(ZapSplit(p1, null, Double.MAX_VALUE), ZapSplit(p2, null, Double.MAX_VALUE)), 1000))
    }
}
