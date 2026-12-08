package com.nostrvault.fips.nearby

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class NearbyRulesTest {
    private val a = "npub1" + "q".repeat(58)
    private val b = "npub1" + "z".repeat(58)

    @Test fun txtCarriesOnlyNpubAndVersion() {
        assertEquals(mapOf("npub" to a, "v" to "1"), NearbyAdvert.txt(a))
    }

    @Test fun peerNpubRefusesOwnMalformedAndMissing() {
        assertEquals(b, NearbyAdvert.peerNpub(mapOf("npub" to " $b "), a))
        assertNull(NearbyAdvert.peerNpub(mapOf("npub" to a), a))
        assertNull(NearbyAdvert.peerNpub(mapOf("npub" to "npub1short"), a))
        assertNull(NearbyAdvert.peerNpub(mapOf("npub" to "npub1" + "b".repeat(58)), a)) // 'b' is not bech32
        assertNull(NearbyAdvert.peerNpub(emptyMap(), a))
    }

    @Test fun serviceNameIsRandomHex() {
        val n = NearbyAdvert.randomServiceName(kotlin.random.Random(1))
        assertTrue(n, Regex("nv-[0-9a-f]{8}").matches(n))
    }

    @Test fun smallerNpubDials() {
        assertTrue(NearbyAdvert.shouldDial(a, b))
        assertFalse(NearbyAdvert.shouldDial(b, a))
    }

    private fun seen(npub: String, lane: NearbyLaneKind = NearbyLaneKind.LOCAL_WIFI, addr: String? = "192.168.43.2:4000", must: Boolean = false) =
        NearbySighting(lane, npub, addr, must)

    @Test fun dialerDialsWhenSmallerAndRedialsOnTimers() {
        val d = NearbyDialer()
        assertEquals(1, d.due(a, listOf(seen(b)), emptySet(), 0).size)
        assertTrue(d.due(a, listOf(seen(b)), emptySet(), 5_000).isEmpty())
        assertEquals(1, d.due(a, listOf(seen(b)), emptySet(), 10_000).size)
        assertTrue("linked: once a minute", d.due(a, listOf(seen(b)), setOf(b), 30_000).isEmpty())
        assertEquals(1, d.due(a, listOf(seen(b)), setOf(b), 70_000).size)
    }

    @Test fun largerWaitsThenFallsBack() {
        val d = NearbyDialer()
        assertTrue(d.due(b, listOf(seen(a)), emptySet(), 0).isEmpty())
        assertTrue(d.due(b, listOf(seen(a)), emptySet(), 29_000).isEmpty())
        assertEquals(1, d.due(b, listOf(seen(a)), emptySet(), 30_000).size)
    }

    @Test fun mustDialOverridesOrderAndNoAddressWaits() {
        val d = NearbyDialer()
        assertEquals(1, d.due(b, listOf(seen(a, NearbyLaneKind.WIFI_DIRECT, must = true)), emptySet(), 0).size)
        assertTrue(NearbyDialer().due(a, listOf(seen(b, addr = null)), emptySet(), 0).isEmpty())
    }

    @Test fun wifiDirectIsPreferredAndLostPeerIsForgotten() {
        val d = NearbyDialer()
        val out = d.due(a, listOf(seen(b), seen(b, NearbyLaneKind.WIFI_DIRECT, "192.168.49.1:4000")), emptySet(), 0)
        assertEquals(NearbyLaneKind.WIFI_DIRECT, out.single().lane)
        d.due(a, emptyList(), emptySet(), 1_000)
        assertEquals("forgotten: dialed again at once", 1, d.due(a, listOf(seen(b)), emptySet(), 2_000).size)
    }

    @Test fun capsAtMaxPeers() {
        val peers = (0 until 12).map { "npub1" + "z".repeat(56) + "q" + "qpzry9x8gf2t"[it] }
        val out = NearbyDialer().due(a, peers.map { seen(it) }, emptySet(), 0)
        assertEquals(NearbyAdvert.MAX_PEERS, out.size)
    }
}
