package com.nostrvault.service

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Minibits fit (RESEARCH/NV_MINIBITS_NWC_FIT_2026_12_11.md §3–§4). */
class MinibitsNwcTest {
    private val minibits = "nostr+walletconnect://abc?relay=wss%3A%2F%2Frelay.minibits.cash&secret=00&lud16=me@minibits.cash"
    private val alby = "nostr+walletconnect://abc?relay=wss://relay.getalby.com/v1&secret=00"

    @After fun tearDown() {
        SharedWalletLink.consume()
        NwcBalanceCache.clear()
    }

    @Test fun `waits fit Minibits' 30 s wake window`() {
        assertEquals(45_000L, MinibitsNwc.CONNECT_TEST_MS)
        assertEquals(35_000L, MinibitsNwc.READ_MS)
    }

    @Test fun `a Minibits link is told apart by its relay, encoded or not`() {
        assertTrue(MinibitsNwc.isMinibits(minibits))
        assertTrue(MinibitsNwc.isMinibits("nostr+walletconnect://abc?relay=wss://relay.minibits.cash&secret=00"))
        assertFalse(MinibitsNwc.isMinibits(alby))
        assertFalse(MinibitsNwc.isMinibits(null))
    }

    @Test fun `timeouts name Minibits and what to do`() {
        val app = WalletApp.of(minibits, null)
        assertEquals(WalletApp.MINIBITS, app)
        assertEquals(
            "Minibits didn't answer, so the link wasn't saved. Open Minibits and try again.",
            WalletAppText.connectTimeout(app),
        )
        assertEquals("Minibits didn't answer. Open Minibits, then pull to refresh.", WalletAppText.readTimeout(app))
        assertEquals("Minibits never got this zap. Open Minibits and zap again.", WalletAppText.zapNeverArrived(app))
        val other = WalletApp.of(alby, null)
        assertFalse(WalletAppText.connectTimeout(other).contains("Minibits"))
        assertFalse(WalletAppText.zapNeverArrived(other).contains("Minibits"))
    }

    @Test fun `only wallet links are taken from a share`() {
        assertFalse(SharedWalletLink.offer("https://example.com"))
        assertFalse(SharedWalletLink.offer(null))
        assertNull(SharedWalletLink.consume())
        assertTrue(SharedWalletLink.offer("  $minibits\n"))
        assertEquals(minibits, SharedWalletLink.consume())
        assertNull("consumed once", SharedWalletLink.consume())
    }

    @Test fun `the kept balance belongs to its own link`() {
        NwcBalanceCache.put(minibits, 1234, now = 5)
        assertEquals(1234L, NwcBalanceCache.forLink(minibits)?.sats)
        assertNull(NwcBalanceCache.forLink(alby))
        assertNull(NwcBalanceCache.forLink(null))
    }

    @Test fun `pay_invoice carries the zap request verbatim as metadata nostr`() {
        val zap = """{"kind":9734,"content":"great post","tags":[["p","aa"]]}"""
        val request = NWCRequest(
            method = "pay_invoice",
            params = NWCParams(invoice = "lnbc1", metadata = buildJsonObject { put("nostr", zap) }),
        )
        val wire = Json.encodeToString(NWCRequest.serializer(), request)
        val params = Json.parseToJsonElement(wire).jsonObject["params"]!!.jsonObject
        assertEquals(zap, params["metadata"]!!.jsonObject["nostr"]!!.jsonPrimitive.content)
        // A plain payment sends no metadata at all.
        val plain = Json.encodeToString(NWCRequest.serializer(), NWCRequest("pay_invoice", NWCParams(invoice = "lnbc1")))
        assertFalse(plain.contains("metadata"))
    }
}
