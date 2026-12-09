package com.nostrvault.util

import okhttp3.OkHttpClient
import okhttp3.Request
import org.junit.Assert.assertEquals
import org.junit.Assert.fail
import org.junit.Test
import java.net.InetAddress
import java.net.ServerSocket
import java.net.SocketTimeoutException
import java.net.UnknownHostException

/**
 * Link previews look a name up once and refuse an answer with any internal
 * address before connecting (Tron A1 twin). #3433's reachedPublicInterceptor
 * checks the socket after it connects; this keeps a rebinding name from being
 * dialled at all.
 */
class CheckedDnsTest {
    private fun ip(s: String) = InetAddress.getByName(s)

    private fun refused(dns: UrlSafety.CheckedDns, host: String) {
        try {
            dns.lookup(host)
            fail("$host should be refused")
        } catch (_: UnknownHostException) {
        }
    }

    @Test fun `a public answer is handed on as it is, looked up once`() {
        var lookups = 0
        val dns = UrlSafety.CheckedDns { lookups++; listOf(ip("93.184.216.34"), ip("2606:2800:220:1::1")) }
        assertEquals(listOf(ip("93.184.216.34"), ip("2606:2800:220:1::1")), dns.lookup("example.com"))
        assertEquals(1, lookups)
    }

    @Test fun `an answer with any internal address is refused`() {
        for (bad in listOf("127.0.0.1", "10.0.0.2", "192.168.1.9", "172.16.0.1", "169.254.1.1", "::1", "fd00::1", "0.0.0.0", "224.0.0.1", "::ffff:127.0.0.1", "2002:7f00:1::1")) {
            refused(UrlSafety.CheckedDns { listOf(ip("93.184.216.34"), ip(bad)) }, "rebind.example")
        }
        refused(UrlSafety.CheckedDns { emptyList() }, "empty.example")
        refused(UrlSafety.CheckedDns { throw IllegalStateException("resolver down") }, "down.example")
    }

    @Test fun `localhost names never reach the resolver`() {
        var lookups = 0
        val dns = UrlSafety.CheckedDns { lookups++; listOf(ip("93.184.216.34")) }
        for (h in listOf("localhost", "LOCALHOST.", "relay.localhost")) refused(dns, h)
        assertEquals(0, lookups)
    }

    @Test fun `a name that rebinds to this device is never dialled`() {
        ServerSocket(0, 1, ip("127.0.0.1")).use { server ->
            server.soTimeout = 500
            // The URL check's own lookup could have been public; the connection's lookup says loopback.
            val client = OkHttpClient.Builder()
                .dns(UrlSafety.CheckedDns { listOf(ip("127.0.0.1")) })
                .addNetworkInterceptor(UrlSafety.reachedPublicInterceptor())
                .build()
            try {
                client.newCall(Request.Builder().url("http://rebind.example:${server.localPort}/").build()).execute().close()
                fail("should not connect")
            } catch (_: UnknownHostException) {
            }
            try {
                server.accept().close()
                fail("a TCP connection reached the loopback server")
            } catch (_: SocketTimeoutException) {
            }
        }
    }
}
