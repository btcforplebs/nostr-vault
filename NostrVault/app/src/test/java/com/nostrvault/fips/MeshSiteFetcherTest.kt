package com.nostrvault.fips

import com.nostrvault.fips.MeshSiteFetcher.Reply
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.RecordedRequest
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.SocketPolicy
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.IOException
import java.net.InetAddress
import java.net.Socket
import java.util.concurrent.TimeUnit
import javax.net.SocketFactory

/** A `.fips` page read through a stand-in door: token path, Host, redirects, caps and the reasons a page fails. */
class MeshSiteFetcherTest {
    private val npub = "npub1z2g42utgkc5tv49xgwy7lplfd8048vuwv9krcc23m828kdjm3cl68tgcyy"
    private val site = "http://$npub.fips/blog/?p=1"
    private lateinit var server: MockWebServer
    private lateinit var base: String

    @Before fun up() {
        server = MockWebServer().apply { start() }
        base = "http://127.0.0.1:${server.port}/tok3n"
    }

    @After fun down() = server.shutdown()

    private fun fetcher(door: (String, Int) -> MeshSiteIngress = { _, _ -> MeshSiteIngress.Ready(base) }) =
        MeshSiteFetcher(door, treeWaitMs = 300, treePollMs = 50, retryWindowMs = 300, retryPauseMs = 50)

    private fun Reply.html() = (this as Reply.Page).html

    @Test fun aPageIsReadThroughTheDoorUnderItsOwnName() {
        server.enqueue(MockResponse().setBody("<h1>hi</h1>").setHeader("Content-Type", "text/html; charset=utf-8")
            .setHeader("Set-Cookie", "a=1"))
        val reply = fetcher().fetch(npub, site, "GET", isMain = true) as Reply.Body
        val req = server.takeRequest(2, TimeUnit.SECONDS)!!
        assertEquals("/tok3n/blog/?p=1", req.path)
        assertEquals("$npub.fips", req.getHeader("Host"))
        assertEquals(200, reply.status)
        assertEquals("text/html", reply.mime)
        assertEquals("UTF-8", reply.charset)
        assertNull(reply.headers["Set-Cookie"])
        assertTrue(reply.headers["Content-Security-Policy"]!!.contains("connect-src http://$npub.fips;"))
        assertEquals("<h1>hi</h1>", reply.stream.readBytes().decodeToString())
    }

    @Test fun aRedirectOnTheSiteMovesThePageAndOneOffItIsSaidNotFollowed() {
        server.enqueue(MockResponse().setResponseCode(302).setHeader("Location", "/new"))
        val same = fetcher().fetch(npub, site, "GET", isMain = true).html()
        assertTrue(same.contains("url=http://$npub.fips/new"))
        server.enqueue(MockResponse().setResponseCode(301).setHeader("Location", "https://tracker.example/x"))
        val off = fetcher().fetch(npub, site, "GET", isMain = true).html()
        for (to in listOf("http://$npub.fips:8080/x", "http://${"npub1sn0wdenkukak0d9dfczzeacvhkrgz92ak56egt7vdgzn8pv2wfqqhrjdv9"}.fips/x")) {
            server.enqueue(MockResponse().setResponseCode(302).setHeader("Location", to))
            val other = fetcher().fetch(npub, site, "GET", isMain = true).html()
            assertTrue(to, other.contains("href=\"$to\"") && !other.contains("http-equiv") && !other.contains("internet"))
        }
        assertTrue("an off-mesh redirect is a page with a link, not a load", off.contains("Open on the web") && !off.contains("http-equiv"))
        server.enqueue(MockResponse().setResponseCode(302).setHeader("Location", "http://site.fips/"))
        assertTrue(fetcher().fetch(npub, site, "GET", isMain = true).html().contains(FipsUrl.htmlEscaped(MeshPage.Refused.title)))
    }

    @Test fun aSubresourceFollowsItsSitesRedirectsOnly() {
        server.enqueue(MockResponse().setResponseCode(302).setHeader("Location", "/b.png"))
        server.enqueue(MockResponse().setBody("png"))
        val ok = fetcher().fetch(npub, "http://$npub.fips/a.png", "GET", isMain = false) as Reply.Body
        assertEquals("png", ok.stream.readBytes().decodeToString())
        server.takeRequest(); assertEquals("/tok3n/b.png", server.takeRequest().path)
        server.enqueue(MockResponse().setResponseCode(302).setHeader("Location", "https://cdn.example/b.png"))
        assertEquals(Reply.Fail, fetcher().fetch(npub, "http://$npub.fips/a.png", "GET", isMain = false))
    }

    @Test fun aSubresourceIsNotFollowedToAnotherPortOfItsNode() {
        for (to in listOf("http://$npub.fips:8080/b.png", "//$npub.fips:4881/b.png")) {
            server.enqueue(MockResponse().setResponseCode(302).setHeader("Location", to))
            assertEquals(to, Reply.Fail, fetcher().fetch(npub, "http://$npub.fips/a.png", "GET", isMain = false))
        }
        assertEquals("only the first ask of each", 2, server.requestCount)
        // Its own port, written out, still works.
        server.enqueue(MockResponse().setResponseCode(302).setHeader("Location", "http://$npub.fips:80/b.png"))
        server.enqueue(MockResponse().setBody("png"))
        val ok = fetcher().fetch(npub, "http://$npub.fips/a.png", "GET", isMain = false) as Reply.Body
        assertEquals("png", ok.stream.readBytes().decodeToString())
    }

    @Test fun formsAreNotSentAnywhere() {
        val reply = fetcher().fetch(npub, site, "POST", isMain = true) as Reply.Page
        assertEquals(405, reply.status)
        assertEquals(0, server.requestCount)
    }

    @Test fun aSiteThatDoesNotAnswerIsSaidSo() {
        repeat(20) { server.enqueue(MockResponse().setSocketPolicy(SocketPolicy.DISCONNECT_AT_START)) }
        var status: String? = "unset"
        val f = fetcher().apply { onStatus = { status = it } }
        assertTrue(f.fetch(npub, site, "GET", isMain = true).html().contains(FipsUrl.htmlEscaped(MeshPage.Unreachable.title)))
        assertTrue("it asked again before giving up: ${server.requestCount}", server.requestCount > 1)
        assertNull("the status clears", status)
    }

    @Test fun aSiteResetWhileTheRouteIsColdIsAskedAgainAndLoads() {
        // Logen 2026-11-14: a cold route resets the first ask (the door's SYN times out before the lookup ends).
        // The page asks again through a fresh door instead of saying "Can't reach this site" at once.
        server.enqueue(MockResponse().setSocketPolicy(SocketPolicy.DISCONNECT_AT_START))
        server.enqueue(MockResponse().setSocketPolicy(SocketPolicy.DISCONNECT_AT_START))
        server.enqueue(MockResponse().setBody("<h1>found</h1>").setHeader("Content-Type", "text/html"))
        var doors = 0
        val seen = mutableListOf<String?>()
        val f = fetcher { _, _ -> doors++; MeshSiteIngress.Ready(base) }.apply { onStatus = { seen += it } }
        val reply = f.fetch(npub, site, "GET", isMain = true) as Reply.Body
        assertEquals("<h1>found</h1>", reply.stream.readBytes().decodeToString())
        assertEquals("each ask opens a fresh door", 3, doors)
        assertTrue(seen.contains("Still reaching this site…"))
        assertNull("the status clears", seen.last())
    }

    /** Another port: FIPS Node's tunnel, here a plain socket to the stand-in server. */
    private fun viaNode(sockets: SocketFactory = SocketFactory.getDefault()) = MeshSiteFetcher(
        { _, _ -> MeshSiteIngress.Failed }, retryWindowMs = 400, retryPauseMs = 20,
        portRoute = object : MeshSiteFetcher.PortRoute {
            override fun tunnel() = sockets
            override fun address(npub: String): InetAddress = InetAddress.getByName("127.0.0.1")
            override fun forget(npub: String) {}
        },
    )

    @Test fun aRequestToAnotherPortIsNeverSentTwice() {
        val port = "http://$npub.fips:${server.port}/on"
        val drops = listOf(
            MockResponse().setSocketPolicy(SocketPolicy.DISCONNECT_AFTER_REQUEST),
            MockResponse().setResponseCode(503).setHeader("Retry-After", "0"),
            MockResponse().setResponseCode(408),
        )
        for ((i, drop) in drops.withIndex()) for (isMain in listOf(true, false)) {
            server.enqueue(drop)
            val before = server.requestCount
            val reply = viaNode().fetch(npub, port, "GET", isMain)
            assertEquals("$i $isMain", 1, server.requestCount - before)
            if (i == 0 && isMain) assertTrue(reply.html().contains(FipsUrl.htmlEscaped(MeshPage.OtherPortSilent.title)))
            if (i == 1) assertEquals(503, (reply as Reply.Body).status)
        }
    }

    @Test fun anotherPortThatNeverConnectedIsAskedAgain() {
        var dials = 0
        val failsTwice = object : SocketFactory() {
            override fun createSocket(): Socket = if (++dials <= 2) throw IOException("no route yet") else Socket()
            override fun createSocket(h: String?, p: Int) = throw IOException()
            override fun createSocket(h: String?, p: Int, l: InetAddress?, lp: Int) = throw IOException()
            override fun createSocket(h: InetAddress?, p: Int) = throw IOException()
            override fun createSocket(h: InetAddress?, p: Int, l: InetAddress?, lp: Int) = throw IOException()
        }
        server.enqueue(MockResponse().setBody("up"))
        val reply = viaNode(failsTwice).fetch(npub, "http://$npub.fips:${server.port}/", "GET", isMain = true) as Reply.Body
        assertEquals("up", reply.stream.readBytes().decodeToString())
        assertEquals(1, server.requestCount)
    }

    /** The door as the engine answers a request that never left: a 504 with the value it was asked with. */
    private fun neverLeft() = object : Dispatcher() {
        val attempts = mutableListOf<String?>()
        var thenAnswer = Int.MAX_VALUE
        override fun dispatch(request: RecordedRequest): MockResponse {
            val attempt = request.getHeader(MeshSiteFetcher.ATTEMPT)
            attempts += attempt
            return if (attempts.size > thenAnswer) MockResponse().setBody("up")
            else MockResponse().setResponseCode(504).setHeader(MeshSiteFetcher.NOT_CONNECTED, attempt.orEmpty())
        }
    }

    @Test fun withoutATunnelAnotherPortHasItsOwnDoor() {
        val asked = mutableListOf<Pair<String, Int>>()
        val f = fetcher { n, port -> asked += n to port; MeshSiteIngress.Ready("$base$port") }
        repeat(4) { server.enqueue(MockResponse().setBody("x")) }
        for (at in listOf("", ":8080", ":8081", ":8080")) f.fetch(npub, "http://$npub.fips$at/a", "GET", isMain = true)
        assertEquals("one door per port, kept", listOf(npub to 80, npub to 8080, npub to 8081), asked)
        val got = List(4) { server.takeRequest(2, TimeUnit.SECONDS)!! }
        assertEquals(listOf("/tok3n80/a", "/tok3n8080/a", "/tok3n8081/a", "/tok3n8080/a"), got.map { it.path })
        assertEquals("$npub.fips:8080", got[1].getHeader("Host"))
        assertNull("port 80 is as before", got[0].getHeader(MeshSiteFetcher.ATTEMPT))
        assertTrue(got[1].getHeader(MeshSiteFetcher.ATTEMPT)!!.matches(Regex("[0-9a-zA-Z]{1,64}")))
    }

    @Test fun aRequestTheDoorNeverSentIsAskedAgainWithAFreshValue() {
        val door = neverLeft().apply { thenAnswer = 2 }
        server.dispatcher = door
        val reply = fetcher().fetch(npub, "http://$npub.fips:8080/", "GET", isMain = true) as Reply.Body
        assertEquals("up", reply.stream.readBytes().decodeToString())
        assertEquals(3, door.attempts.toSet().size)
    }

    @Test fun theDoors504IsNeverThePagesAnswer() {
        server.dispatcher = neverLeft()
        val url = "http://$npub.fips:8080/"
        assertTrue(fetcher().fetch(npub, url, "GET", isMain = true).html().contains(FipsUrl.htmlEscaped(MeshPage.Unreachable.title)))
        assertEquals(Reply.Fail, fetcher().fetch(npub, url, "GET", isMain = false))
    }

    @Test fun throughTheDoorARequestThatMayHaveArrivedIsNeverSentTwice() {
        val drops = listOf(
            MockResponse().setSocketPolicy(SocketPolicy.DISCONNECT_AFTER_REQUEST),
            MockResponse().setSocketPolicy(SocketPolicy.DISCONNECT_AT_START),
            MockResponse().setResponseCode(503).setHeader("Retry-After", "0"),
            MockResponse().setResponseCode(408),
            MockResponse().setResponseCode(504),
            MockResponse().setResponseCode(504).setHeader(MeshSiteFetcher.NOT_CONNECTED, "guessed"),
            MockResponse().setResponseCode(502).setHeader(MeshSiteFetcher.NOT_CONNECTED, "guessed"),
        )
        for ((i, drop) in drops.withIndex()) for (isMain in listOf(true, false)) {
            server.enqueue(drop)
            val before = server.requestCount
            val reply = fetcher().fetch(npub, "http://$npub.fips:8080/on", "GET", isMain)
            assertEquals("$i $isMain", 1, server.requestCount - before)
            if (i < 2) assertEquals("$i", !isMain, reply == Reply.Fail) else assertTrue("the site's own answer", reply is Reply.Body)
        }
    }

    @Test fun meshOffOnAnotherPortNamesBothWaysToOpenIt() {
        val off = fetcher { _, _ -> MeshSiteIngress.MeshOff }.fetch(npub, "http://$npub.fips:8080/", "GET", isMain = true).html()
        assertTrue(off.contains(FipsUrl.htmlEscaped(MeshPage.MeshOffOtherPort.detail)))
    }

    @Test fun theRequestTimeoutOutlastsTheLookupAndTheDoorsConnect() {
        // Fork lookup ladder 1+2+4+8 s, door SYN timeout 20 s (fips-v2 stack.rs).
        assertTrue(MeshSiteFetcher.REQUEST_TIMEOUT_S > 35)
        assertTrue(MeshSiteFetcher.RETRY_WINDOW_MS >= MeshSiteFetcher.REQUEST_TIMEOUT_S * 1000)
    }

    @Test fun aPageTooBigForTheCapIsRefused() {
        server.enqueue(MockResponse().setBody("").setHeader("Content-Length", MeshSiteFetcher.PAGE_BYTE_CAP + 1))
        // The declared length alone answers: MockWebServer would otherwise stall on the missing bytes.
        assertTrue(fetcher().fetch(npub, site, "GET", isMain = true).html().contains(FipsUrl.htmlEscaped(MeshPage.TooBig.title)))
    }

    @Test fun theMeshWaitsForItsTreeThenSaysWhy() {
        var asks = 0
        var status: String? = "unset"
        val f = fetcher { _, _ -> asks++; MeshSiteIngress.NotReady }
        f.onStatus = { status = it }
        assertTrue(f.fetch(npub, site, "GET", isMain = true).html().contains(FipsUrl.htmlEscaped(MeshPage.NotReady.title)))
        assertTrue("it asked again while waiting", asks > 1)
        assertNull("the status clears", status)
        assertTrue(fetcher { _, _ -> MeshSiteIngress.MeshOff }.fetch(npub, site, "GET", isMain = true).html().contains(FipsUrl.htmlEscaped(MeshPage.MeshOff.title)))
        assertEquals(Reply.Fail, fetcher { _, _ -> MeshSiteIngress.MeshOff }.fetch(npub, site, "GET", isMain = false))
    }

    @Test fun ingressCodesReadAsTheBrowserSaysThem() {
        assertEquals(MeshSiteIngress.NotReady, MeshSiteIngress.fromCode(FipsBridge.ERR_NO_TREE))
        assertEquals("no seeds: no tree will ever come", MeshSiteIngress.NoSeeds, MeshSiteIngress.fromCode(-10, publicSeeds = false))
        assertEquals(MeshSiteIngress.EngineOff, MeshSiteIngress.fromCode(FipsBridge.ERR_NOT_RUNNING))
        for (rc in listOf(-1, -5, -6, -9, -11)) assertEquals("rc $rc", MeshSiteIngress.Failed, MeshSiteIngress.fromCode(rc))
    }
}
