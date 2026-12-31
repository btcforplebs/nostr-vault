package com.nostrvault.service

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** A wallet's error, short and plain for the pending zap pill (Zeus rate limit, 2026-12-31). */
class WalletWordsTest {
    @Test fun `zeus passing on its mint's json reads as the mint's words`() {
        val e = NWCWalletException("INVALID_INVOICE", "Http transport error Some(429): {\"detail\":\"Rate limit exceeded.\"}")
        assertEquals("Rate limit exceeded", WalletWords.of(e))
        assertEquals("Zeus said: Rate limit exceeded", WalletAppText.walletSaid(WalletApp.ZEUS, WalletWords.of(e)))
        assertEquals("Your wallet said: Rate limit exceeded", WalletAppText.walletSaid(WalletApp.OTHER, WalletWords.of(e)))
    }

    @Test fun `plain words stay, json without a reason stays whole, a blank message is the code`() {
        assertEquals("Payment in progress", WalletWords.of(NWCWalletException("INVALID_INVOICE", "Payment in progress.")))
        assertEquals("oops {\"a\":1}", WalletWords.clean("oops {\"a\":1}"))
        assertEquals("INTERNAL", WalletWords.of(NWCWalletException("INTERNAL", "  ")))
        assertEquals("route failed", WalletWords.clean("route\n   failed"))
    }

    @Test fun `long words are cut for the pill`() {
        val words = WalletWords.clean("x".repeat(200))
        assertEquals(WalletWords.MAX, words.length)
        assertTrue(words.endsWith("…"))
    }
}
