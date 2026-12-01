package com.nostrvault.service.calls

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class CallPathTest {
    @Test fun `FIPS path stays off until the engine lands - every call is STUN-only`() {
        assertFalse(CallSettings().fipsPathEnabled)
        assertEquals(CallPath.Path.STUN, CallPath.pick(CallSettings(), peerOffersFips = true))
    }

    @Test fun `FIPS only when switched on and the peer offers it`() {
        val on = CallSettings(fipsPathEnabled = true)
        assertEquals(CallPath.Path.FIPS, CallPath.pick(on, peerOffersFips = true))
        assertEquals(CallPath.Path.STUN, CallPath.pick(on, peerOffersFips = false))
    }

    @Test fun `STUN list has no TURN entry`() {
        assertTrue(CallMedia.STUN_SERVERS.isNotEmpty())
        assertTrue(CallMedia.STUN_SERVERS.all { it.startsWith("stun:") })
    }
}
