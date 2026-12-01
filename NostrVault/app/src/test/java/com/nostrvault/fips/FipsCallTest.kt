package com.nostrvault.fips

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The strings here are what calls_json() in fips-v2-android/src/call.rs
 * printed in a two-node run (2026-12-01): a punch that never went direct.
 */
class FipsCallTest {

    @Test fun `a failed call carries its reason`() {
        val calls = FipsBridge.parseCalls(
            """{"calls":[{"call_id":"call-e2e","dropped":33,""" +
                """"npub":"npub1ec6derr9a34644ckyjedssdzc0cmp2t3sgk5tqtzgaewh5j4lp4s25gjhl",""" +
                """"reason":"no direct path","rx_bytes":0,"state":"failed","tx_bytes":0}]}"""
        )
        assertEquals(1, calls.size)
        val call = calls[0]
        assertEquals("call-e2e", call.callId)
        assertTrue(call.isFailed)
        assertFalse(call.isDirect)
        assertEquals("no direct path", call.reason)
        assertEquals(33L, call.dropped)
    }

    @Test fun `punching has no reason and no call is an empty list`() {
        val calls = FipsBridge.parseCalls(
            """{"calls":[{"call_id":"c","dropped":0,"npub":"npub1x","rx_bytes":5,"state":"punching","tx_bytes":7}]}"""
        )
        assertEquals(null, calls[0].reason)
        assertEquals(5L, calls[0].rxBytes)
        assertEquals(7L, calls[0].txBytes)
        assertEquals(emptyList<FipsCall>(), FipsBridge.parseCalls("""{"calls":[]}"""))
        assertEquals(emptyList<FipsCall>(), FipsBridge.parseCalls("not json"))
    }
}
