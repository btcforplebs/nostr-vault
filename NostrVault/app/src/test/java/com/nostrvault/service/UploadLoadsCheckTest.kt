package com.nostrvault.service

import android.util.Base64
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.ServerRefusal
import com.nostrvault.fips.HomeVaultSender
import com.nostrvault.relay.HavenConfig
import com.nostrvault.service.BlossomService.PostUploadOutcome
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkStatic
import io.mockk.spyk
import io.mockk.unmockkAll
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import okhttp3.Dns
import okhttp3.OkHttpClient
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import okhttp3.mockwebserver.SocketPolicy
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.net.InetAddress
import java.util.Collections

/**
 * A server that says "stored" must also serve the file before a post carries its link (nostr.media, 2026-12-25).
 * The servers are stubs on 127.0.0.1 under public-looking names, which only this test's client resolves.
 */
class UploadLoadsCheckTest {
    private val sha = "c".repeat(64)
    private val stubs = mutableListOf<MockWebServer>()

    /** A media server that takes every upload unless [onPut] says otherwise; [onGet] answers the nth (from 1) ask for the file. */
    private inner class Server(name: String, onPut: () -> MockResponse? = { null }, onGet: (Int) -> MockResponse) {
        val gets: MutableList<RecordedRequest> = Collections.synchronizedList(mutableListOf())
        val puts = java.util.concurrent.atomic.AtomicInteger()
        private val web = MockWebServer().also { stubs += it }
        val url: String

        init {
            lateinit var base: String
            web.dispatcher = object : Dispatcher() {
                override fun dispatch(request: RecordedRequest): MockResponse = when (request.method) {
                    "PUT" -> run { puts.incrementAndGet(); onPut() } ?: MockResponse().setBody("""{"url":"$base/$sha.jpg","sha256":"$sha"}""")
                    // What a Nostr Vault says to HEAD for a file no note names yet.
                    "HEAD" -> MockResponse().setResponseCode(404)
                    else -> { gets += request; onGet(gets.size) }
                }
            }
            web.start(InetAddress.getByName("127.0.0.1"), 0)
            base = "http://$name.example.com:${web.port}"
            url = base
        }
        val link get() = "$url/$sha.jpg"
    }

    private fun status(code: Int) = MockResponse().setResponseCode(code)
    private val silent get() = MockResponse().setSocketPolicy(SocketPolicy.NO_RESPONSE)

    private fun service(servers: List<Server>, homeVault: HomeVaultSender = mockk(relaxed = true) {
        every { homeVaultNpub } returns null
    }): BlossomService {
        mockkStatic(Base64::class)
        every { Base64.encodeToString(any(), any()) } returns "x"
        val config = mockk<ConfigStore>(relaxed = true)
        every { config.config } returns MutableStateFlow(
            HavenConfig(ownerNpub = "npub1owner", relayPort = 9, blossomMirrors = servers.map { it.url }))
        val signer = mockk<NostrService>(relaxed = true)
        coEvery { signer.signEventAsync(any(), any(), any(), any(), any()) } returns NostrEvent(
            "e".repeat(64), "p".repeat(64), 1L, 24242, listOf(listOf("t", "upload")), "x", "s".repeat(128))
        val stubDns = object : Dns {
            override fun lookup(hostname: String) = listOf(InetAddress.getByName("127.0.0.1"))
        }
        val s = spyk(BlossomService(config, signer, mockk(relaxed = true), mockk(relaxed = true), homeVault))
        every { s.remoteClient } returns OkHttpClient.Builder().dns(stubDns).build()
        // The phone's own relay has its copy.
        mockkStatic("com.nostrvault.service.BlossomServiceLocalUploadKt")
        coEvery { s.saveToLocalRelay(any<File>(), any(), any(), any()) } returns true
        return s
    }

    private fun post(s: BlossomService, skip: Boolean = false): PostUploadOutcome {
        val f = File.createTempFile("loads", ".bin").apply { writeBytes(ByteArray(8)); deleteOnExit() }
        return runBlocking { s.uploadForPost(f, sha, "image/jpeg", skipOutsideServers = skip) }
    }

    @After fun off() {
        unmockkAll()
        stubs.forEach { it.shutdown() }
        BlossomRefusals.clear(sha)
    }

    @Test fun `a file that loads is posted after one ask, with no key in it`() {
        val a = Server("a") { status(206) }
        assertEquals(PostUploadOutcome.Hosted(a.link), post(service(listOf(a))))
        assertEquals(1, a.gets.size)
        // Not the plain link: a slow server's CDN would keep that 404 for readers.
        assertTrue(a.gets[0].path!!.startsWith("/$sha.jpg?check="))
        assertNull(a.gets[0].getHeader("Authorization"))
    }

    @Test fun `a server that keeps nothing loses to the next one`() {
        val liar = Server("liar") { status(404) }
        val good = Server("good") { status(200) }
        assertEquals(PostUploadOutcome.Hosted(good.link), post(service(listOf(liar, good))))
    }

    /** One round of asks per server: a server that just lost the file isn't sent it a second time. */
    @Test fun `when every server loses it the post stops at once and every server is named`() {
        val liar = Server("liar") { status(404) }
        val gone = Server("gone") { status(410) }
        val outcome = post(service(listOf(liar, gone))) as PostUploadOutcome.SavedOnDevice
        assertEquals(listOf(liar.url, gone.url), outcome.unreachable)
        assertEquals(setOf(liar.url to true, gone.url to true), outcome.refusals.map { it.server to it.lost }.toSet())
        // Every ask gets past a cached 404 with its own query; only the last ask is the plain link.
        val perRound = UploadLoadsCheck.RETRY_DELAYS_MS.size + 2
        for (server in listOf(liar, gone)) {
            assertEquals(1, server.puts.get())
            val asks = server.gets.map { it.path!! }
            assertEquals(perRound, asks.size)
            assertEquals("/$sha.jpg", asks.last())
            assertEquals(perRound - 1, asks.dropLast(1).filter { it.startsWith("/$sha.jpg?check=") }.toSet().size)
        }
    }

    @Test fun `only a server that didn't refuse gets the second try`() {
        var tries = 0
        val liar = Server("liar") { status(404) }
        val waking = Server("waking", onPut = { if (++tries <= BlossomService.MAX_UPLOAD_RETRIES) status(503) else null }) { status(200) }
        assertEquals(PostUploadOutcome.Hosted(waking.link), post(service(listOf(liar, waking))))
        assertEquals(1, liar.puts.get())
    }

    @Test fun `a server that just refused isn't sent the file again, but stays in the answer`() {
        val liar = Server("liar") { status(404) }
        val full = Server("full", onPut = { status(413) }) { status(404) }
        val known = ServerRefusal(liar.url, 404, lost = true)
        val f = File.createTempFile("loads", ".bin").apply { writeBytes(ByteArray(8)); deleteOnExit() }
        val outcome = runBlocking { service(listOf(liar, full)).uploadForPost(f, sha, "image/jpeg", justRefused = listOf(known)) }
        assertEquals(0, liar.puts.get())
        assertEquals(listOf(liar.url to 404, full.url to 413), (outcome as PostUploadOutcome.SavedOnDevice).refusals.map { it.server to it.status })
    }

    /** The vault has the photo, but its link would open for nobody else yet. */
    @Test fun `a photo only the home vault has waits, and goes out once a public server has it`() {
        var up = false
        val down = Server("down", onPut = { if (up) null else status(413) }) { status(200) }
        val s = service(listOf(down), mockk(relaxed = true) { every { homeVaultNpub } returns "npub1vault" })
        assertEquals(listOf(413), (post(s) as PostUploadOutcome.SavedOnDevice).refusals.map { it.status })
        // A second photo of the same post, which skips the servers.
        assertEquals(PostUploadOutcome.SavedOnDevice(listOf(down.url)), post(s, skip = true))
        // What the waiting post asks on each try, reading the photo from this phone's relay.
        val relay = MockWebServer().also { stubs += it }
        relay.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest) = MockResponse().setBody("photo")
        }
        relay.start(InetAddress.getByName("127.0.0.1"), 0)
        every { s.localBlossomURL() } returns "http://127.0.0.1:${relay.port}"
        assertNull(runBlocking { s.hostLocalBlob(sha, "image/jpeg") })
        up = true
        assertEquals(down.link, runBlocking { s.hostLocalBlob(sha, "image/jpeg") })
    }

    /** `PUT /mirror`: the server says 200 and gives a link. */
    private fun mirrorCopy(fileStatus: Int): Pair<MirrorReply, Int> {
        var asks = 0
        val s = service(emptyList())
        every { s.remoteClient } returns OkHttpClient.Builder().addInterceptor { chain ->
            val request = chain.request()
            val put = request.method == "PUT"
            if (!put) asks++
            val body = if (put) """{"url":"https://copy.example.com/$sha.mp3","sha256":"$sha"}""" else ""
            okhttp3.Response.Builder().request(request).protocol(okhttp3.Protocol.HTTP_1_1).message("x")
                .code(if (put) 200 else fileStatus).body(okhttp3.ResponseBody.create(null, body)).build()
        }.build()
        return runBlocking { s.mirrorRequest("https://copy.example.com", "https://first.example.com/$sha.mp3", sha, "x") } to asks
    }

    @Test fun `an audio copy that isn't there is left out`() {
        assertEquals(MirrorReply.Failed, mirrorCopy(404).first)
    }

    @Test fun `an audio copy that loads, or can't be checked, is kept`() {
        val kept = MirrorReply.Hosted("https://copy.example.com/$sha.mp3")
        assertEquals(kept to 1, mirrorCopy(206))
        assertEquals(kept to 1, mirrorCopy(503))
    }

    @Test fun `a slow but honest server is posted once the file shows up`() {
        val slow = Server("slow") { n -> status(if (n < 3) 404 else 200) }
        assertEquals(PostUploadOutcome.Hosted(slow.link), post(service(listOf(slow))))
        assertEquals(3, slow.gets.size)
    }

    @Test fun `no answer leaves the upload as it was`() {
        val quiet = Server("quiet") { silent }
        assertEquals(PostUploadOutcome.Hosted(quiet.link), post(service(listOf(quiet))))
        assertEquals(1, quiet.gets.size)
    }

    @Test fun `home-network and fips links are not asked for`() = runBlocking {
        // Every ask would be a 404 here, so true means nothing was asked.
        val asked = Collections.synchronizedList(mutableListOf<String>())
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            asked += chain.request().url.host
            okhttp3.Response.Builder().request(chain.request()).protocol(okhttp3.Protocol.HTTP_1_1)
                .code(404).message("x").body(okhttp3.ResponseBody.create(null, "")).build()
        }.build()
        for (home in listOf("https://192.168.1.5", "https://mac.tail1.ts.net", "http://npub1x.fips")) {
            assertTrue(home, UploadLoadsCheck.loads(client, "$home/$sha", home, delaysMs = emptyList()))
        }
        assertTrue(asked.isEmpty())
        assertFalse(UploadLoadsCheck.loads(client, "https://media.example.com/$sha", "https://media.example.com", delaysMs = emptyList()))
    }

    @Test fun `refusals and server errors leave the upload as it was`() {
        for (code in listOf(401, 403, 429, 500, 503)) {
            val odd = Server("odd$code") { status(code) }
            assertEquals("$code", PostUploadOutcome.Hosted(odd.link), post(service(listOf(odd))))
            assertEquals("$code", 1, odd.gets.size)
        }
    }
}
