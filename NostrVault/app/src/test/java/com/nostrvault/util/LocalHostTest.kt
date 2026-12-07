package com.nostrvault.util

import com.nostrvault.data.model.groups.GroupRef
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Every spelling of this device or the local network is caught, not just the literal four. */
class LocalHostTest {
    @Test fun loopbackSpellings() {
        for (h in listOf("127.0.0.1", "127.1.2.3", "localhost", "localhost.", "LOCALHOST", "a.localhost", "0.0.0.0",
            "::1", "[::1]", "::", "0:0:0:0:0:0:0:1", "::ffff:127.0.0.1", "[::ffff:7f00:1]", "0:0:0:0:0:ffff:7f00:0001")) {
            assertTrue(h, LocalHost.isLoopback(h))
        }
        for (h in listOf("relay.example.com", "8.8.8.8", "10.0.0.1", "::ffff:8.8.8.8", "localhost.example.com")) {
            assertFalse(h, LocalHost.isLoopback(h))
        }
    }

    @Test fun localNetworkRanges() {
        for (h in listOf("10.1.2.3", "172.16.0.1", "172.31.255.255", "192.168.4.1", "169.254.1.1", "100.64.0.1",
            "box.local", "box.local.", "fd00::1", "fc12::1", "fe80::1", "::ffff:192.168.1.1", "[::ffff:c0a8:101]")) {
            assertTrue(h, LocalHost.isLocal(h))
        }
        for (h in listOf("relay.example.com", "172.32.0.1", "100.128.0.1", "8.8.8.8", "2001:db8::1", "::ffff:8.8.8.8")) {
            assertFalse(h, LocalHost.isLocal(h))
        }
    }

    @Test fun groupRelaysOnThisDeviceOrTheLanAreRefused() {
        val refused = GroupRef.Parsed.Refused(GroupRef.ParseError.LOOPBACK_RELAY)
        for (url in listOf("wss://localhost./", "wss://[::ffff:127.0.0.1]", "wss://127.0.0.2", "wss://192.168.1.10",
            "wss://10.0.0.5:7777", "wss://[fe80::1]", "wss://nas.local")) {
            assertEquals(url, refused, GroupRef.make(url, "g1"))
        }
        // The debug test relay: real loopback only, and only with the flag.
        assertTrue(GroupRef.make("ws://127.0.0.1:2929", "g1", allowLoopbackWs = true) is GroupRef.Parsed.Ok)
        assertEquals(refused, GroupRef.make("ws://192.168.1.10", "g1", allowLoopbackWs = true))
        assertTrue(GroupRef.make("wss://relay.example.com", "g1") is GroupRef.Parsed.Ok)
    }
}
