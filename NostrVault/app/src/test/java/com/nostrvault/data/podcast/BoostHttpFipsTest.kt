package com.nostrvault.data.podcast

import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.net.SocketAddress
import java.util.concurrent.CopyOnWriteArrayList
import javax.net.SocketFactory
import kotlinx.coroutines.runBlocking
import okhttp3.Request
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** A `.fips` name a stranger's boost note, page or feed points at never reaches DNS: it would tell the resolver the npub. */
class BoostHttpFipsTest {
    private val mesh = "npub1zz87rqy3g8c0tvstratmsph5jfp6ar3tpqmquynawv7du2aeq6gqr88wux.fips"
    private val public = InetAddress.getByAddress(byteArrayOf(93, 184.toByte(), 216.toByte(), 34))
    private val usual = BoostHttp.resolve

    /** Every name that reached DNS. */
    private val looked = CopyOnWriteArrayList<String>()
    private val server = MockWebServer()
    private val feeds = PodcastFeedLoader { error("no subscriptions here") }

    init {
        BoostHttp.resolve = { looked += it; listOf(public) }
    }

    @After fun tearDown() {
        BoostHttp.resolve = usual
        server.shutdown()
    }

    /** The app's client, whose connections to the public address end at [server]. */
    private val client by lazy {
        server.start()
        BoostHttp.client.newBuilder().socketFactory(object : SocketFactory() {
            override fun createSocket() = object : Socket() {
                override fun connect(to: SocketAddress?, timeout: Int) =
                    super.connect(InetSocketAddress(InetAddress.getLoopbackAddress(), server.port), timeout)
                override fun getInetAddress(): InetAddress = public
            }
            override fun createSocket(h: String?, p: Int) = throw UnsupportedOperationException()
            override fun createSocket(h: String?, p: Int, l: InetAddress?, lp: Int) = throw UnsupportedOperationException()
            override fun createSocket(h: InetAddress?, p: Int) = throw UnsupportedOperationException()
            override fun createSocket(h: InetAddress?, p: Int, l: InetAddress?, lp: Int) = throw UnsupportedOperationException()
        }).build()
    }

    private fun get(url: String) = runCatching { client.newCall(Request.Builder().url(url).build()).execute().use { it.body!!.string() } }

    @Test
    fun `a boost note's page`() = runBlocking {
        for (host in listOf(mesh, mesh.uppercase(), "$mesh.", "site.fips")) {
            val note = BoostNote(showGuid = null, itemGuid = null, pageUrl = "https://$host/episode", trackLine = null, showLine = null, sentenceTarget = null)
            val resolver = BoostNoteResolver(feeds)
            resolver.prepare(note, network = true)
            assertEquals(BoostNoteResolver.State.NotFound, resolver.state(note))
        }
        assertEquals(emptyList<String>(), looked)
    }

    @Test
    fun `a page that redirects to one`() {
        server.enqueue(MockResponse().setResponseCode(302).setHeader("Location", "http://$mesh/episode"))
        assertTrue(get("http://show.example/episode").isFailure)
        assertEquals(listOf("show.example"), looked)
        assertEquals("only the first page was read", 1, server.requestCount)
    }

    @Test
    fun `the feed a page names`() = runBlocking {
        val url = "https://$mesh/feed.xml"
        feeds.load(url, publicOnly = true)
        assertTrue(feeds.state(url) is PodcastFeedLoader.State.Failed)
        assertEquals(emptyList<String>(), looked)
    }

    @Test
    fun `every other name resolves as before`() {
        for (host in listOf("show.example", "fips.example", "myfips")) {
            server.enqueue(MockResponse().setBody("ok"))
            assertEquals(host, "ok", get("http://$host/").getOrNull())
        }
        assertEquals(listOf("show.example", "fips.example", "myfips"), looked)
        BoostHttp.resolve = { looked += it; listOf(InetAddress.getLoopbackAddress()) }
        assertTrue("an internal answer is still refused", get("http://inside.example/").isFailure)
    }
}
