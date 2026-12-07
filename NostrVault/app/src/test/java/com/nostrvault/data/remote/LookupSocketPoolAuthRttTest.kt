package com.nostrvault.data.remote

import com.nostrvault.service.RelayAuthResponder
import com.nostrvault.service.RelayStatusRecorder
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Test
import java.net.InetAddress
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/**
 * A slow signer outlasts the post's timeout, then the relay takes a round
 * trip to answer the resent EVENT (Tron, #3211): the post must report the
 * relay's real OK, not the earlier "auth-required:" refusal.
 */
class LookupSocketPoolAuthRttTest {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val server = MockWebServer()
    private val later = Executors.newSingleThreadScheduledExecutor()
    private var pool: LookupSocketPool? = null

    @Before fun setUp() {
        RelayAuthResponder.resetForTests()
        RelayStatusRecorder.resetForTests()
        RelayAuthResponder.install(object : RelayAuthResponder.Policy {
            override val account = "aa"
            override fun isOwnRelay(url: String) = true
            override fun signsSilently() = true
            override suspend fun sign(url: String, challenge: String, account: String, silentOnly: Boolean): Pair<String, String> {
                delay(1_000) // longer than the post's 500 ms timeout
                return "auth1" to """{"id":"auth1","kind":22242,"tags":[["challenge","$challenge"]]}"""
            }
        })
    }

    @After fun tearDown() {
        pool?.closeAll()
        scope.cancel()
        later.shutdownNow()
        server.shutdown()
        RelayAuthResponder.resetForTests()
        RelayStatusRecorder.resetForTests()
        RateLimitBackoff.clearForTest()
    }

    @Test
    fun `resent post's OK one round trip after the sign-in still counts`() {
        var events = 0
        server.enqueue(MockResponse().withWebSocketUpgrade(object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: okhttp3.Response) {
                webSocket.send("""["AUTH","chal"]""")
            }
            override fun onMessage(webSocket: WebSocket, text: String) {
                when {
                    text.startsWith("[\"EVENT\"") && events++ == 0 ->
                        webSocket.send("""["OK","ev1",false,"auth-required: members only"]""")
                    text.startsWith("[\"EVENT\"") -> later.schedule({
                        webSocket.send("""["OK","ev1",true,""]""")
                    }, 700, TimeUnit.MILLISECONDS)
                    text.startsWith("[\"AUTH\"") -> webSocket.send("""["OK","auth1",true,""]""")
                }
            }
            override fun onClosing(webSocket: WebSocket, code: Int, reason: String) { webSocket.close(1000, null) }
        }))
        server.start(InetAddress.getByName("127.0.0.1"), 0)
        val url = "ws://127.0.0.1:${server.port}/"
        val p = LookupSocketPool(
            scope = scope,
            connectionFactory = { WebSocketClient(it, scope, autoReconnect = false, answersAuth = true) },
        )
        pool = p
        val result = runBlocking { p.publish(url, "ev1", """{"id":"ev1","kind":1}""", 500) }
        assertEquals(true to "", result)
        assertEquals(2, events)
    }
}
