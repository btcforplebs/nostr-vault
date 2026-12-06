package com.nostrvault.data.remote

import com.nostrvault.service.RelayAuthResponder
import com.nostrvault.service.RelayStatusRecorder
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Test
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * The shipped sockets against a real relay that wants a NIP-42 sign-in
 * before any read or post, like nostr.land / aggr.nostr.land
 * (RESEARCH/NV_NIP42_AUTH_REQUIRED_2026_12_07.md, "The local test relay").
 *
 * Skipped unless NV_AUTH_RELAY (e.g. ws://127.0.0.1:7942) and NV_AUTH_SEC (a
 * throwaway hex key) are set; signs with `nak`. Never point it at a public relay.
 */
class RelayAuthLiveRelayTest {
    private val url = System.getenv("NV_AUTH_RELAY").orEmpty()
    private val sec = System.getenv("NV_AUTH_SEC").orEmpty()
    private val nak = System.getenv("NV_NAK") ?: "nak"
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val clients = mutableListOf<WebSocketClient>()
    private val signs = java.util.concurrent.atomic.AtomicInteger()

    private fun nak(vararg args: String): String {
        val p = ProcessBuilder(listOf(nak) + args).redirectInput(java.io.File("/dev/null")).start()
        val out = p.inputStream.bufferedReader().readText()
        p.waitFor(30, TimeUnit.SECONDS)
        return out.trim()
    }

    private val pubkey by lazy { nak("key", "public", sec) }

    private fun install(silent: Boolean, own: Boolean = true, signDelayMs: Long = 0) {
        RelayAuthResponder.install(object : RelayAuthResponder.Policy {
            override val account get() = pubkey
            override fun isOwnRelay(url: String) = own
            override fun signsSilently() = silent
            override suspend fun sign(url: String, challenge: String, account: String, silentOnly: Boolean): Pair<String, String>? {
                signs.incrementAndGet()
                delay(signDelayMs)
                val json = nak("event", "-k", "22242", "-c", "", "--sec", sec, "-t", "relay=$url", "-t", "challenge=$challenge")
                val id = Json.parseToJsonElement(json).jsonObject["id"]!!.jsonPrimitive.content
                return id to json
            }
        })
    }

    @Before fun setUp() {
        assumeTrue("NV_AUTH_RELAY / NV_AUTH_SEC not set", url.isNotEmpty() && sec.isNotEmpty())
        RelayAuthResponder.resetForTests()
        RelayStatusRecorder.resetForTests()
    }

    @After fun tearDown() {
        clients.forEach { it.disconnect() }
        scope.cancel()
        RelayAuthResponder.resetForTests()
        RelayStatusRecorder.resetForTests()
        RateLimitBackoff.clearForTest()
    }

    private fun client(keepUp: Boolean = false) =
        WebSocketClient(url, scope, autoReconnect = keepUp, keepUpInBackground = keepUp, answersAuth = true).also { clients += it }

    /** Seeds a note as the account (nak signs in itself). */
    private fun seed(content: String, kind: Int = 1, tags: List<String> = emptyList()): String {
        val args = mutableListOf("event", "--auth", "--sec", sec, "-k", "$kind", "-c", content)
        tags.forEach { args += listOf("-t", it) }
        args += url
        val out = nak(*args.toTypedArray())
        return Regex("\"id\":\"([0-9a-f]{64})\"").find(out)?.groupValues?.get(1) ?: error("seed failed: $out")
    }

    /** A one-shot read that ends at its first EOSE or CLOSED, as hashtags, reels and emoji sets do. */
    private fun read(filter: String): List<String> {
        val c = client()
        val got = CopyOnWriteArrayList<String>()
        val done = CountDownLatch(1)
        val job = scope.launch(start = CoroutineStart.UNDISPATCHED) {
            c.messages.collect { m ->
                if (!m.contains("\"r1\"")) return@collect
                got += m
                if (m.startsWith("[\"EOSE\"") || m.startsWith("[\"CLOSED\"")) done.countDown()
            }
        }
        c.connect()
        c.send("""["REQ","r1",$filter]""")
        done.await(20, TimeUnit.SECONDS)
        job.cancel()
        return got.toList()
    }

    @Test
    fun `own relay with the key in the app - a one-shot read gets the events`() {
        install(silent = true)
        val id = seed("nip42 live read ${System.nanoTime()}")
        val got = read("""{"ids":["$id"]}""")
        assertTrue("got $got", got.any { it.startsWith("[\"EVENT\"") && it.contains(id) })
        assertTrue("got $got", got.last().startsWith("[\"EOSE\""))
    }

    @Test
    fun `relay not in your lists - never signed in to, read ends refused`() {
        install(silent = true, own = false)
        val got = read("""{"kinds":[1],"limit":1}""")
        assertEquals(1, got.size)
        assertTrue(got[0].startsWith("[\"CLOSED\"") && got[0].contains("auth-required"))
        assertEquals(0, signs.get())
    }

    @Test
    fun `bunker or Amber without a tap - nothing signs, read ends refused`() {
        install(silent = false)
        val got = read("""{"kinds":[1],"limit":1}""")
        assertTrue("got $got", got.single().startsWith("[\"CLOSED\""))
        assertEquals(0, signs.get())
    }

    @Test
    fun `live DM socket gets a gift wrap sent after it subscribed`() {
        install(silent = true)
        val c = client(keepUp = true)
        val got = CopyOnWriteArrayList<String>()
        val eose = CountDownLatch(1)
        val arrived = CountDownLatch(1)
        scope.launch(start = CoroutineStart.UNDISPATCHED) {
            c.messages.collect { m ->
                if (m.startsWith("[\"EOSE\",\"dm-live")) eose.countDown()
                if (m.startsWith("[\"EVENT\",\"dm-live")) { got += m; arrived.countDown() }
            }
        }
        scope.launch(start = CoroutineStart.UNDISPATCHED) {
            c.connectionState.collect { s ->
                if (s == WebSocketClient.ConnectionState.CONNECTED) {
                    c.send("""["REQ","dm-live-17",{"kinds":[1059],"#p":["$pubkey"],"since":${System.currentTimeMillis() / 1000 - 60}}]""")
                }
            }
        }
        c.connect()
        assertTrue("no EOSE: the live DM REQ was never answered", eose.await(20, TimeUnit.SECONDS))
        val wrap = seed("wrapped ${System.nanoTime()}", kind = 1059, tags = listOf("p=$pubkey"))
        assertTrue("gift wrap never arrived live", arrived.await(20, TimeUnit.SECONDS))
        assertTrue(got.any { it.contains(wrap) })
    }

    /**
     * Tom's Q3 case: a bunker account, the post refused for sign-in, the
     * user taps "Sign in now" and the bunker takes 12 s to sign. The send
     * after the tap (broadcastConfirmed's next try, or another post) has a
     * 10 s timeout; before the hold it reported refused at 10 s.
     */
    @Test
    fun `bunker tap with a 12 s signer - the post still lands past its 10 s timeout`() = runBlocking {
        install(silent = false, signDelayMs = 12_000)
        val pool = LookupSocketPool()
        val json = nak("event", "--sec", sec, "-k", "1", "-c", "nip42 slow bunker post ${System.nanoTime()}")
        val id = Json.parseToJsonElement(json).jsonObject["id"]!!.jsonPrimitive.content
        val (first, why) = pool.publish(url, id, json, timeoutMs = 10_000)
        assertTrue("no tap yet, so the relay must refuse: $why", !first && why.startsWith("auth-required"))
        // The relay page's "Sign in now" on the pool's open socket.
        assertTrue(RelayAuthResponder.signInNow(url))
        val started = System.currentTimeMillis()
        val (ok, msg) = pool.publish(url, id, json, timeoutMs = 10_000)
        val took = System.currentTimeMillis() - started
        pool.closeAll()
        assertTrue("post refused after ${took}ms: $msg", ok)
        assertTrue("answered before the signer could have: ${took}ms", took >= 10_000)
    }
}
