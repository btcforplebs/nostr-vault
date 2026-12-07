package com.nostrvault.data.remote

import com.nostrvault.service.RelayAuthResponder
import com.nostrvault.service.RelayStatusRecorder
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Test
import java.net.InetAddress
import java.util.concurrent.CopyOnWriteArrayList

/**
 * A client with answersAuth against a real socket (D-O9): a REQ sent right
 * after connect(), before the handshake (as the follow-list fetch does), is
 * still sent again once the relay accepts the sign-in.
 */
class WebSocketClientAuthTest {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val server = MockWebServer()
    private val heard = CopyOnWriteArrayList<String>()
    private var client: WebSocketClient? = null

    @Before fun setUp() {
        RelayAuthResponder.resetForTests()
        RelayStatusRecorder.resetForTests()
        RelayAuthResponder.install(object : RelayAuthResponder.Policy {
            override val account = "aa"
            override fun isOwnRelay(url: String) = true
            override fun signsSilently() = true
            override suspend fun sign(url: String, challenge: String, account: String, silentOnly: Boolean) =
                "auth1" to """{"id":"auth1","kind":22242,"tags":[["challenge","$challenge"]]}"""
        })
    }

    @After fun tearDown() {
        client?.disconnect()
        scope.cancel()
        server.shutdown()
        RelayAuthResponder.resetForTests()
        RelayStatusRecorder.resetForTests()
        RateLimitBackoff.clearForTest()
    }

    @Test
    fun `REQ sent before the handshake is sent again after the sign-in`() {
        server.enqueue(MockResponse().withWebSocketUpgrade(object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: okhttp3.Response) {
                webSocket.send("""["AUTH","chal"]""")
            }
            override fun onMessage(webSocket: WebSocket, text: String) {
                heard += text
                when {
                    text.startsWith("[\"REQ\"") && heard.none { it.startsWith("[\"AUTH\"") } ->
                        webSocket.send("""["CLOSED","contacts-1","auth-required: members only"]""")
                    text.startsWith("[\"AUTH\"") -> webSocket.send("""["OK","auth1",true,""]""")
                }
            }
            override fun onClosing(webSocket: WebSocket, code: Int, reason: String) { webSocket.close(1000, null) }
        }))
        server.start(InetAddress.getByName("127.0.0.1"), 0)
        val c = WebSocketClient("ws://127.0.0.1:${server.port}/", scope, autoReconnect = false, answersAuth = true)
        client = c
        c.connect()
        val req = """["REQ","contacts-1",{"kinds":[3]}]"""
        c.send(req)

        val end = System.currentTimeMillis() + 5_000
        while (heard.count { it == req } < 2 && System.currentTimeMillis() < end) Thread.sleep(20)
        assertEquals(listOf(req, """["AUTH",{"id":"auth1","kind":22242,"tags":[["challenge","chal"]]}]""", req), heard.toList().let {
            // The CLOSED can land before or after the AUTH goes out; only the order of what we sent matters here.
            listOf(it.first { s -> s == req }, it.first { s -> s.startsWith("[\"AUTH\"") }, it.last())
        })
        assertEquals(2, heard.count { it == req })
    }

    /** A relay like nostr.land / aggr.nostr.land: every REQ before the sign-in gets CLOSED "auth-required:". */
    private fun paidRelay(accept: Boolean = true) = object : WebSocketListener() {
        @Volatile var signedIn = false
        override fun onOpen(webSocket: WebSocket, response: okhttp3.Response) {
            webSocket.send("""["AUTH","chal"]""")
        }
        override fun onMessage(webSocket: WebSocket, text: String) {
            heard += text
            when {
                text.startsWith("[\"AUTH\"") -> {
                    signedIn = accept
                    webSocket.send(if (accept) """["OK","auth1",true,""]""" else """["OK","auth1",false,"restricted: not paid"]""")
                }
                text.startsWith("[\"REQ\"") && !signedIn -> {
                    webSocket.send("""["AUTH","chal"]""")
                    webSocket.send("""["CLOSED","read-1","auth-required: auth required for aggregator"]""")
                }
                text.startsWith("[\"REQ\"") -> {
                    webSocket.send("""["EVENT","read-1",{"id":"e1","kind":1}]""")
                    webSocket.send("""["EOSE","read-1"]""")
                }
            }
        }
        override fun onClosing(webSocket: WebSocket, code: Int, reason: String) { webSocket.close(1000, null) }
    }

    /** What a one-shot reader that ends at its first EOSE or CLOSED (hashtags, reels, emoji sets...) gets. */
    private fun readUntilEnd(c: WebSocketClient): List<String> {
        val got = CopyOnWriteArrayList<String>()
        val done = java.util.concurrent.CountDownLatch(1)
        val job = scope.launch(start = kotlinx.coroutines.CoroutineStart.UNDISPATCHED) {
            c.messages.collect { msg ->
                if (msg.startsWith("[\"AUTH\"") || msg.startsWith("[\"OK\"")) return@collect
                got += msg
                if (msg.startsWith("[\"EOSE\"") || msg.startsWith("[\"CLOSED\"")) done.countDown()
            }
        }
        c.connect()
        c.send("""["REQ","read-1",{"kinds":[1]}]""")
        done.await(5, java.util.concurrent.TimeUnit.SECONDS)
        job.cancel()
        return got.toList()
    }

    @Test
    fun `a reader that ends at CLOSED gets the resend's events after the sign-in`() {
        server.enqueue(MockResponse().withWebSocketUpgrade(paidRelay()))
        server.start(InetAddress.getByName("127.0.0.1"), 0)
        val c = WebSocketClient("ws://127.0.0.1:${server.port}/", scope, autoReconnect = false, answersAuth = true)
        client = c
        assertEquals(
            listOf("""["EVENT","read-1",{"id":"e1","kind":1}]""", """["EOSE","read-1"]"""),
            readUntilEnd(c),
        )
    }

    @Test
    fun `the held CLOSED reaches the reader when the relay turns the sign-in down`() {
        server.enqueue(MockResponse().withWebSocketUpgrade(paidRelay(accept = false)))
        server.start(InetAddress.getByName("127.0.0.1"), 0)
        val c = WebSocketClient("ws://127.0.0.1:${server.port}/", scope, autoReconnect = false, answersAuth = true)
        client = c
        assertEquals(listOf("""["CLOSED","read-1","auth-required: auth required for aggregator"]"""), readUntilEnd(c))
    }

    @Test
    fun `the held CLOSED reaches the reader when the signer won't sign`() {
        RelayAuthResponder.install(object : RelayAuthResponder.Policy {
            override val account = "aa"
            override fun isOwnRelay(url: String) = true
            override fun signsSilently() = true
            override suspend fun sign(url: String, challenge: String, account: String, silentOnly: Boolean): Pair<String, String>? = null
        })
        server.enqueue(MockResponse().withWebSocketUpgrade(paidRelay()))
        server.start(InetAddress.getByName("127.0.0.1"), 0)
        val c = WebSocketClient("ws://127.0.0.1:${server.port}/", scope, autoReconnect = false, answersAuth = true)
        client = c
        assertEquals(listOf("""["CLOSED","read-1","auth-required: auth required for aggregator"]"""), readUntilEnd(c))
    }

    @Test
    fun `a relay not in your lists is never signed in to and its CLOSED passes at once`() {
        RelayAuthResponder.install(object : RelayAuthResponder.Policy {
            override val account = "aa"
            override fun isOwnRelay(url: String) = false
            override fun signsSilently() = true
            override suspend fun sign(url: String, challenge: String, account: String, silentOnly: Boolean) =
                error("must not sign for a relay outside the lists")
        })
        server.enqueue(MockResponse().withWebSocketUpgrade(paidRelay()))
        server.start(InetAddress.getByName("127.0.0.1"), 0)
        val c = WebSocketClient("ws://127.0.0.1:${server.port}/", scope, autoReconnect = false, answersAuth = true)
        client = c
        assertEquals(listOf("""["CLOSED","read-1","auth-required: auth required for aggregator"]"""), readUntilEnd(c))
        assertEquals(0, heard.count { it.startsWith("[\"AUTH\"") })
    }
}
