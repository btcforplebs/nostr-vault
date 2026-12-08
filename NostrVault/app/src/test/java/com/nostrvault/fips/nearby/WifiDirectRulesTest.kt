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
}
