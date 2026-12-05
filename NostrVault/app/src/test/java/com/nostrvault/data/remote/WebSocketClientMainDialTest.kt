package com.nostrvault.data.remote

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import okhttp3.OkHttpClient
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.net.InetAddress
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

/**
 * LAUNCH-4: connect() and send() on main never wait for the dial. The first
 * client lookup waits for the TLS warm-up ([WebSocketClient.clientFor] is held
 * on a latch here), and that wait used to freeze cold launches.
 */
class WebSocketClientMainDialTest {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val server = MockWebServer()
    private val warmUp = CountDownLatch(1)
    private val clients = mutableListOf<WebSocketClient>()
    private val realOnMain = WebSocketClient.onMainThread
    private val realClientFor = WebSocketClient.clientFor

    @Before
    fun setUp() {
        WebSocketClient.onMainThread = { Thread.currentThread().name == MAIN }
        WebSocketClient.clientFor = { local ->
            warmUp.await(10, TimeUnit.SECONDS)
            realClientFor(local)
        }
    }

    @After
    fun tearDown() {
        warmUp.countDown()
        clients.forEach { it.disconnect() }
        WebSocketClient.onMainThread = realOnMain
        WebSocketClient.clientFor = realClientFor
        scope.cancel()
        server.shutdown()
        RateLimitBackoff.clearForTest()
    }

    private fun client(url: String) =
        WebSocketClient(url, scope, autoReconnect = false).also { clients += it }

    /** Runs [block] on a thread tagged as main; the ms it took, or -1 if it is still running after 2 s. */
    private fun onMain(block: () -> Unit): Long {
        val start = System.nanoTime()
        val t = thread(name = MAIN) { block() }
        t.join(2_000)
        return if (t.isAlive) -1 else (System.nanoTime() - start) / 1_000_000
    }

    private fun waitFor(what: String, check: () -> Boolean) {
        val end = System.currentTimeMillis() + 5_000
        while (!check()) {
            if (System.currentTimeMillis() > end) throw AssertionError("timed out waiting for $what")
            Thread.sleep(20)
        }
    }

    private fun upgrade() = MockResponse().withWebSocketUpgrade(object : WebSocketListener() {
        override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
            webSocket.close(1000, null)
        }
    })

    @Test
    fun `connect on main returns while the client lookup still waits, then the socket opens`() {
        server.enqueue(upgrade())
        server.start(InetAddress.getByName("127.0.0.1"), 0)
        val c = client("ws://127.0.0.1:${server.port}/")

        val ms = onMain { c.connect() }
        assertTrue("connect() on main waited for the dial (${ms} ms)", ms in 0..500)
        assertEquals(WebSocketClient.ConnectionState.CONNECTING, c.connectionState.value)

        warmUp.countDown()
        waitFor("socket open") { c.connectionState.value == WebSocketClient.ConnectionState.CONNECTED }
    }

    @Test
    fun `send on main does not wait behind a dial off main`() {
        server.enqueue(upgrade())
        server.start(InetAddress.getByName("127.0.0.1"), 0)
        val c = client("ws://127.0.0.1:${server.port}/")
        thread(name = "nv-other") { c.connect() } // dials here, stuck in the lookup
        Thread.sleep(100)

        val ms = onMain { c.send("[\"REQ\",\"x\",{}]") }
        assertTrue("send() on main waited for the dial (${ms} ms)", ms in 0..500)
    }

    @Test
    fun `disconnect before the handed-off dial runs means no dial`() {
        server.start(InetAddress.getByName("127.0.0.1"), 0)
        val c = client("ws://127.0.0.1:${server.port}/")
        onMain {
            c.connect()
            c.disconnect()
        }
        warmUp.countDown()
        Thread.sleep(300)
        assertEquals(0, server.requestCount)
        assertEquals(WebSocketClient.ConnectionState.DISCONNECTED, c.connectionState.value)
    }

    @Test
    fun `a blocked or held relay dialled from main still ends DISCONNECTED`() {
        val url = "ws://127.0.0.1:1/"
        RateLimitBackoff.limited(url)
        warmUp.countDown()
        val c = client(url)
        onMain { c.connect() }
        waitFor("held dial ends") { c.connectionState.value == WebSocketClient.ConnectionState.DISCONNECTED }
    }

    private companion object {
        const val MAIN = "tagged-main"
    }
}
