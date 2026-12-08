package com.nostrvault.fips.nearby

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class NsdRulesTest {
    @Test fun onlyNearbyV4IsTaken() {
        for (ok in listOf("10.1.2.3", "172.20.10.1", "192.168.43.1", "169.254.9.9")) assertTrue(ok, NsdRules.isNearbyV4(ok))
        for (bad in listOf("8.8.8.8", "172.32.0.1", "100.64.0.1", "127.0.0.1", "192.169.1.1", "1.2.3", "300.1.1.1", "")) assertFalse(bad, NsdRules.isNearbyV4(bad))
    }

    @Test fun picksLinkLocalThenHotspotRanges() {
        assertEquals("169.254.1.2:9", NsdRules.pickAddress(listOf("10.0.0.2", "169.254.1.2", "192.168.43.5"), 9))
        assertEquals("192.168.43.5:9", NsdRules.pickAddress(listOf("10.0.0.2", "192.168.43.5"), 9))
        assertEquals("10.0.0.2:9", NsdRules.pickAddress(listOf("8.8.8.8", "10.0.0.2"), 9))
    }

    @Test fun noUsableAddressOrPortGivesNull() {
        assertNull(NsdRules.pickAddress(listOf("8.8.8.8"), 9))
        assertNull(NsdRules.pickAddress(emptyList(), 9))
        assertNull(NsdRules.pickAddress(listOf("10.0.0.2"), 0))
    }

    @Test fun upstreamFipsLanAdvertsAreSkipped() {
        val npub = "npub1" + "q".repeat(58)
        assertTrue(NsdRules.isNostrVaultAdvert(mapOf("npub" to npub, "v" to "1")))
        assertFalse(NsdRules.isNostrVaultAdvert(mapOf("npub" to npub, "v" to "1", "scope" to "fips-overlay-v1")))
        assertFalse(NsdRules.isNostrVaultAdvert(mapOf("npub" to npub)))
    }
}
