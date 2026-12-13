package com.nostrvault.service

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Zeus as the recommended wallet (RESEARCH/NV_ZEUS_NWC_FIT_2026_12_13.md §3). */
class WalletAppTest {
    private val zeus = "nostr+walletconnect://abc?relay=wss://relay.getalby.com/v1&secret=00&lud16=me@zeuspay.com"
    private val minibits = "nostr+walletconnect://abc?relay=wss%3A%2F%2Frelay.minibits.cash&secret=00"

    @Test fun `Zeus is known only by the tag its paste button saves`() {
        assertEquals(WalletApp.ZEUS, WalletApp.of(zeus, "zeus"))
        // Zeus' default relay is Alby's: an untagged link is just "your wallet".
        assertEquals(WalletApp.OTHER, WalletApp.of(zeus, null))
        assertEquals(WalletApp.OTHER, WalletApp.of(null, null))
    }

    @Test fun `a Minibits link linked before Zeus keeps its Minibits wording`() {
        assertEquals(WalletApp.MINIBITS, WalletApp.of(minibits, null))
        assertEquals(WalletApp.MINIBITS, WalletApp.of(minibits, "minibits"))
        assertEquals(WalletApp.ZEUS, WalletApp.of(minibits, "zeus"))
        assertEquals("minibits", WalletApp.MINIBITS.tag)
        assertNull(WalletApp.OTHER.tag)
    }

    @Test fun `Zeus copy names Zeus and what to do`() {
        val app = WalletApp.ZEUS
        assertTrue(WalletAppText.connectTimeout(app).startsWith("Zeus didn't answer, so the link wasn't saved."))
        assertTrue(WalletAppText.connectTimeout(app).contains("Persistent Mode"))
        assertEquals("Zeus didn't answer. Open Zeus, then pull to refresh.", WalletAppText.readTimeout(app))
        assertEquals("Zeus never got this zap. Open Zeus and zap again.", WalletAppText.zapNeverArrived(app))
        assertEquals("Checking Zeus… This takes a few seconds.", WalletAppText.checking(app))
    }

    @Test fun `M6 Spendable note says what the number is`() {
        assertEquals("Zeus shares what's left of the budget you gave Nostr Vault.", WalletAppText.spendableNote(WalletApp.ZEUS))
        assertEquals("Minibits shares what one mint can pay.", WalletAppText.spendableNote(WalletApp.MINIBITS))
        assertNull(WalletAppText.spendableNote(WalletApp.OTHER))
    }

    @Test fun `Z1 RESTRICTED or UNAUTHORIZED from Zeus means the connection is gone`() {
        assertTrue(WalletAppText.isExpired(WalletApp.ZEUS, NWCWalletException("RESTRICTED", "expired")))
        assertTrue(WalletAppText.isExpired(WalletApp.ZEUS, NWCWalletException("UNAUTHORIZED", "deleted")))
        assertFalse(WalletAppText.isExpired(WalletApp.ZEUS, NWCWalletException("INSUFFICIENT_BALANCE", "budget")))
        // Another wallet's RESTRICTED still reads as a pay-only link.
        assertFalse(WalletAppText.isExpired(WalletApp.OTHER, NWCWalletException("RESTRICTED", "no")))
        assertFalse(WalletAppText.isExpired(WalletApp.MINIBITS, NWCWalletException("UNAUTHORIZED", "no")))
    }
}
