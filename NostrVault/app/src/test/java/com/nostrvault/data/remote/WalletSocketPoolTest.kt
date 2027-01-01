package com.nostrvault.data.remote

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotSame
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.net.InetAddress

/**
 * The wallet's socket can't wait behind relay sockets (NV Android 184, 01-01):
 * an open OkHttp 4.12 websocket holds one of its client's call slots for its
 * whole life, so with 64 relay sockets open on a 64-call client the wallet's
 * socket sat queued and the zap failed as "Couldn't reach your wallet".
 * Repro kit: RESEARCH/NV_ANDROID_ZAP_WALLET_DROP_KIT_2027_01_01. Loopback only.
 */
class WalletSocketPoolTest {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val server = MockWebServer()
    private val clients = mutableListOf<WebSocketClient>()
    private val relayLimit = WebSocketClient.sharedClient.dispatcher.maxRequests
    private val walletLimit = WebSocketClient.walletClient.dispatcher.maxRequests

    @Before
    fun setUp() {
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest) = MockResponse().withWebSocketUpgrade(object : WebSocketListener() {
                override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
                    webSocket.close(1000, null)
                }
            })
        }
        server.start(InetAddress.getByName("127.0.0.1"), 0)
    }

    @After
    fun tearDown() {
        clients.forEach { it.disconnect() }
        scope.cancel()
        WebSocketClient.sharedClient.dispatcher.maxRequests = relayLimit
        WebSocketClient.walletClient.dispatcher.maxRequests = walletLimit
        server.shutdown()
        RateLimitBackoff.clearForTest()
    }

    private val url get() = "ws://127.0.0.1:${server.port}/"

    private fun client(forWallet: Boolean) =
        WebSocketClient(url, scope, autoReconnect = false, forWallet = forWallet).also { clients += it }

    private fun WebSocketClient.isOpen() = connectionState.value == WebSocketClient.ConnectionState.CONNECTED

    private fun waitFor(what: String, timeoutMs: Long = 10_000, check: () -> Boolean) {
        val end = System.currentTimeMillis() + timeoutMs
        while (!check()) {
            if (System.currentTimeMillis() > end) throw AssertionError("timed out waiting for $what")
            Thread.sleep(20)
        }
    }

    @Test
    fun `relay sockets get more than OkHttp's 64 calls and the wallet has its own`() {
        assertEquals(WebSocketClient.SHARED_MAX_REQUESTS, relayLimit)
        assertTrue(relayLimit >= 256)
        assertNotSame(WebSocketClient.sharedClient.dispatcher, WebSocketClient.walletClient.dispatcher)
    }

    @Test
    fun `with 64 relay sockets open on a 64-call client the wallet still opens`() {
        // The old limit, as in 184.
        WebSocketClient.sharedClient.dispatcher.maxRequests = 64
        val relays = List(64) { client(forWallet = false).also { it.connect() } }
        waitFor("64 relay sockets open") { relays.all { it.isOpen() } }

        // Control: the 65th relay socket waits in OkHttp's queue, as the wallet's did in 184.
        val relay65 = client(forWallet = false).also { it.connect() }
        Thread.sleep(1_500)
        assertTrue("65th relay socket should be queued", !relay65.isOpen())
        assertEquals(1, WebSocketClient.sharedClient.dispatcher.queuedCallsCount())

        val wallet = client(forWallet = true).also { it.connect() }
        waitFor("wallet socket open", 5_000) { wallet.isOpen() }
        assertTrue(WebSocketClient.callCounts(), WebSocketClient.callCounts().contains("relays running=64 queued=1"))
    }

    @Test
    fun `a wallet dial dropped before it opened is cancelled and holds no host`() {
        WebSocketClient.walletClient.dispatcher.maxRequests = 1
        val first = client(forWallet = true).also { it.connect() }
        waitFor("first wallet socket open") { first.isOpen() }
        val stuck = client(forWallet = true).also { it.connect() }
        // Past the abandoned-dial hold, as a 90 s zap wait is.
        Thread.sleep(WebSocketClient.ABANDONED_DIAL_HOLD_MS + 300)
        assertTrue(!stuck.isOpen())
        stuck.disconnect()
        assertEquals("a wallet dial that never started holds no host", 0L, RateLimitBackoff.remainingMs(url))

        // The slot frees: a cancelled dial must not go out now (a close() would still dial).
        first.disconnect()
        Thread.sleep(1_000)
        assertEquals(1, server.requestCount)
    }

    @Test
    fun `the timeout warning carries counts and states only`() {
        val line = com.nostrvault.service.NWCService.timeoutWarning(
            sent = false, state = WebSocketClient.ConnectionState.CONNECTING, counts = WebSocketClient.callCounts(),
        )
        assertTrue(line, line.startsWith("Wallet request timed out (sent=false, socket=connecting); relays running="))
        assertTrue(line, !line.contains("ws://") && !line.contains("wss://") && !line.contains("nostr+walletconnect"))
    }
}
