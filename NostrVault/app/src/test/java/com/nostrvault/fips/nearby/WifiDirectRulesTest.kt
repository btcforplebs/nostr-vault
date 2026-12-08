package com.nostrvault.fips.nearby

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class WifiDirectRulesTest {
    private val a = "npub1" + "q".repeat(58)
    private val b = "npub1" + "z".repeat(58)

    @Test fun portMustBeAValidPort() {
        assertEquals(4242, WifiDirectRules.port(mapOf("port" to "4242")))
        assertNull(WifiDirectRules.port(mapOf("port" to "0")))
        assertNull(WifiDirectRules.port(mapOf("port" to "70000")))
        assertNull(WifiDirectRules.port(mapOf("port" to "x")))
        assertNull(WifiDirectRules.port(emptyMap()))
    }

    @Test fun largerAsksSmallerOwns() {
        assertTrue(WifiDirectRules.weAsk(b, a))
        assertFalse(WifiDirectRules.weAsk(a, b))
    }

    @Test fun advertHasNoAddress() {
        val txt = NearbyAdvert.txt(a) + ("port" to "4242")
        assertEquals(setOf("npub", "v", "port"), txt.keys)
        assertTrue(txt.values.none { it.contains('.') || it.contains(':') })
    }

    private fun f(npub: String, device: String, seen: Long) = WifiDirectRules.Found(npub, 4242, device, seen)
    private val big = "npub1" + "zz".repeat(29)
    private val c = "npub1" + "m".repeat(58)

    @Test fun staleEntriesExpire() {
        val m = hashMapOf("d1" to f(a, "d1", 0L), "d2" to f(c, "d2", 50_000L))
        assertTrue(WifiDirectRules.prune(m, 100_000L))
        assertEquals(setOf("d2"), m.keys)
        assertFalse(WifiDirectRules.prune(m, 100_000L))
    }

    @Test fun foundIsCapped() {
        val m = HashMap<String, WifiDirectRules.Found>()
        for (i in 0 until WifiDirectRules.MAX_FOUND + 5) WifiDirectRules.remember(m, f(a, "d$i", i.toLong()))
        assertEquals(WifiDirectRules.MAX_FOUND, m.size)
        assertFalse("d0" in m)
        assertTrue("d${WifiDirectRules.MAX_FOUND + 4}" in m)
    }

    @Test fun restedTargetIsSkippedForTheNext() {
        val list = listOf(f(c, "fake", 0L), f(a, "real", 0L))
        assertEquals("fake", WifiDirectRules.target(list, big, emptyMap(), 1_000L)?.device)
        assertEquals("real", WifiDirectRules.target(list, big, mapOf("fake" to 5_000L), 1_000L)?.device)
        assertEquals("fake", WifiDirectRules.target(list, big, mapOf("fake" to 5_000L), 6_000L)?.device)
        assertNull(WifiDirectRules.target(list, c, emptyMap(), 0L))
    }

    @Test fun aRotatingDeviceAddressCannotDodgeTheNpubRest() {
        val list = listOf(f(c, "fake2", 0L), f(a, "real", 0L))
        val rested = mapOf(WifiDirectRules.npubKey(c) to 5_000L)
        assertEquals("real", WifiDirectRules.target(list, big, rested, 1_000L)?.device)
    }

    @Test fun aPeerTheEngineLinkedIsNotAskedAgain() {
        val list = listOf(f(c, "x", 0L), f(a, "y", 0L))
        assertEquals("y", WifiDirectRules.target(list, big, emptyMap(), 0L, linked = setOf(c))?.device)
        assertNull(WifiDirectRules.target(list, big, emptyMap(), 0L, linked = setOf(a, c)))
    }

    @Test fun addressedSightingWinsTheNpub() {
        val k = NearbyLaneKind.WIFI_DIRECT
        val out = WifiDirectRules.onePerNpub(listOf(NearbySighting(k, a, null), NearbySighting(k, a, "192.168.49.1:4242", mustDial = true)))
        assertEquals(1, out.size)
        assertTrue(out[0].mustDial)
    }
}
