package com.nostrvault.util

import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.IOException
import java.net.InetAddress

/** Twin of Apple PrivateHostGuardV6Tests (#3427) plus the reached-address check (#3428). */
class UrlSafetyV6Test {

    private fun internal(literal: String) = UrlSafety.isInternalAddress(InetAddress.getByName(literal))

    @Test fun ipv4CompatibleFormsAreInternal() {
        assertTrue(internal("::"))
        assertTrue(internal("::1"))
        assertTrue(internal("::127.0.0.1"))
        assertTrue(internal("::7f00:1"))
        assertTrue(internal("::10.0.0.1"))
        assertTrue(internal("::8.8.8.8")) // whole ::/96 is refused, like Apple and web
        assertTrue(UrlSafety.isBlockedHost("[::127.0.0.1]"))
    }

    @Test fun sixToFourIsInternal() {
        assertTrue(internal("2002:7f00:1::"))
        assertTrue(internal("2002:c0a8:101::1"))
        assertTrue(internal("2002:808:808::1"))
    }

    @Test fun teredoIsInternal() {
        assertTrue(internal("2001::1"))
        assertTrue(internal("2001:0:4136:e378:8000:63bf:80ff:fffe")) // client 127.0.0.1 inverted
    }

    @Test fun otherSpecialV6RangesAreInternal() {
        assertTrue(internal("fec0::1"))         // site-local
        assertTrue(internal("fd00::1"))         // ULA
        assertTrue(internal("fe80::1"))         // link-local
        assertTrue(internal("ff02::1"))         // multicast
        assertTrue(internal("2001:db8::1"))     // documentation
        assertTrue(internal("::ffff:0:7f00:1")) // SIIT
        assertTrue(internal("64:ff9b:1::1"))    // local NAT64
        assertTrue(internal("64:ff9b::7f00:1")) // NAT64 of 127.0.0.1
        assertTrue(internal("64:ff9b::a00:1"))  // NAT64 of 10.0.0.1
    }

    @Test fun mappedV4IsJudgedByItsV4() {
        assertTrue(internal("::ffff:127.0.0.1"))
        assertTrue(internal("::ffff:192.168.1.1"))
        assertFalse(internal("::ffff:8.8.8.8"))
    }

    @Test fun publicV6StaysPublic() {
        assertFalse(internal("2606:4700:4700::1111"))
        assertFalse(internal("2001:4860:4860::8888"))  // 2001:4860 is not Teredo
        assertFalse(internal("64:ff9b::808:808"))     // NAT64 of 8.8.8.8
        assertFalse(internal("2003::1"))
    }

    @Test fun v6RuleOnRawBytes() {
        // Bypasses JDK literal parsing, which could fold some forms to Inet4Address.
        val compat = ByteArray(16).also { it[12] = 127; it[15] = 1 }
        assertTrue(UrlSafety.isInternalV6(compat))
        assertTrue(UrlSafety.isInternalV6(ByteArray(15)))
    }

    @Test fun reachedAddressCheckRefusesLoopbackPeer() {
        MockWebServer().use { server ->
            server.enqueue(MockResponse().setBody("<html></html>"))
            server.start(InetAddress.getByName("127.0.0.1"), 0)
            val client = OkHttpClient.Builder()
                .addNetworkInterceptor(UrlSafety.reachedPublicInterceptor())
                .build()
            try {
                client.newCall(Request.Builder().url(server.url("/")).build()).execute().close()
                fail("loopback peer must be refused")
            } catch (e: IOException) {
                assertTrue(e.message!!.contains("not a public address"))
            }
            assertEquals(0, server.requestCount) // refused before the request was written
        }
    }

    @Test fun reachedAddressCheckPassesPublicPeer() {
        MockWebServer().use { server ->
            server.enqueue(MockResponse().setBody("ok"))
            server.start(InetAddress.getByName("127.0.0.1"), 0)
            val seen = mutableListOf<InetAddress>()
            val client = OkHttpClient.Builder()
                .addNetworkInterceptor(UrlSafety.reachedPublicInterceptor { seen += it; false })
                .build()
            client.newCall(Request.Builder().url(server.url("/")).build()).execute().use {
                assertEquals("ok", it.body!!.string())
            }
            assertEquals(listOf(InetAddress.getByName("127.0.0.1")), seen)
        }
    }
}
