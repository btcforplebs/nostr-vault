package com.nostrvault.service

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.relay.HavenConfig
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.flow.MutableStateFlow
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.SocketPolicy
import org.junit.After
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.InetAddress
import java.net.ServerSocket
import java.util.concurrent.TimeUnit

/**
 * A dead server can't hold a "Delete from this device" check past its limit
 * (Tron, #4553 M3): the client's 10 s limits were per step, so a slow answer
 * under each of them, or several dead addresses, had no end. Here the limit is 1 s.
 */
class DeleteHereTimeLimitTest {
    private val hash = "d".repeat(64)
    private val limit = 1_000L
    private val servers = mutableListOf<MockWebServer>()

    @After fun stop() = servers.forEach { it.shutdown() }

    private fun service(): BlossomService {
        val configStore = mockk<ConfigStore>(relaxed = true)
        every { configStore.config } returns MutableStateFlow(HavenConfig(ownerNpub = "npub1owner"))
        return BlossomService(configStore, mockk(relaxed = true), mockk(relaxed = true), mockk(relaxed = true), mockk(relaxed = true))
    }

    private fun server(response: MockResponse): String = MockWebServer().also {
        servers += it
        it.enqueue(response)
        it.start(InetAddress.getByName("127.0.0.1"), 0)
    }.url("/").toString().trimEnd('/')

    /** Asks once; fails unless the answer is "no" and came within the limit (plus slack for the JVM). */
    private fun assertStopsInTime(server: String) {
        val started = System.nanoTime()
        val held = service().askServerHolds(server, hash, 10, limitMs = limit)
        val tookMs = TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - started)
        assertFalse(held)
        assertTrue("took $tookMs ms", tookMs < limit + 1_500)
    }

    @Test fun `a server that answers slower than the limit but inside each step's is cut off`() =
        // Headers after 5 s: under the 10 s read limit, so only the whole-call limit stops it.
        assertStopsInTime(server(MockResponse().setHeadersDelay(5, TimeUnit.SECONDS).setResponseCode(206)))

    @Test fun `a server that never answers is cut off`() =
        assertStopsInTime(server(MockResponse().setSocketPolicy(SocketPolicy.NO_RESPONSE)))

    @Test fun `a closed port fails at once`() {
        val port = ServerSocket(0, 1, InetAddress.getByName("127.0.0.1")).use { it.localPort }
        assertStopsInTime("http://127.0.0.1:$port")
    }

    @Test fun `no route is cut off`() =
        // TEST-NET-1: nothing answers there, so the connect waits until something stops it.
        assertStopsInTime("https://192.0.2.1")
}
