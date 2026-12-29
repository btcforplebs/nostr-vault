package com.nostrvault.fips

import com.nostrvault.fips.MeshSiteFetcher.Reply
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.SocketPolicy
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.net.SocketException
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import javax.net.SocketFactory
import kotlin.concurrent.thread

/** A `.fips` site on a port other than 80: FIPS Node's tunnel, the npub's own fd address, never the system's DNS. */
class MeshPortRouteTest {
    private val npub = "npub1z2g42utgkc5tv49xgwy7lplfd8048vuwv9krcc23m828kdjm3clss4j33m" // checksum valid: the fd address needs it
    private fun ip(text: String) = InetAddress.getByName(text)

    @Test fun theAddressIsTheOneTheNpubDerives() {
        // fd + the first 15 bytes of SHA-256 of the key (fips FipsAddress), checked against a Python derivation.
        assertEquals(ip("fd7a:a109:3710:cb70:4068:d101:fe9c:ec6a"), MeshPortRoute.fipsAddress(npub))
        assertNull("a mistyped npub never becomes a stranger's address", MeshPortRoute.fipsAddress(npub.dropLast(1) + "q"))
        assertNull(MeshPortRoute.fipsAddress("nsec1z2g42utgkc5tv49xgwy7lplfd8048vuwv9krcc23m828kdjm3cl68tgcyy"))
        assertNull(MeshPortRoute.fipsAddress("site"))
    }

    @Test fun tailscaleAndOtherAddressesAreNotFips() {
        assertTrue(MeshPortRoute.isFipsAddress(ip("fd32:1::5")))
        assertFalse("Tailscale's ULA is not the mesh", MeshPortRoute.isFipsAddress(ip("fd7a:115c:a1e0::1")))
        assertTrue("fd7a outside Tailscale's /48 is", MeshPortRoute.isFipsAddress(ip("fd7a:a109::1")))
        assertFalse(MeshPortRoute.isFipsAddress(ip("fe80::1")))
        assertFalse(MeshPortRoute.isFipsAddress(ip("10.0.0.1")))
    }

    @Test fun aTunnelThatGoesBeforeTheDialSendsNothing() {
        val title = FipsUrl.htmlEscaped(MeshPage.OtherPort.title)
        val server = MockWebServer().apply { start(ip("127.0.0.1"), 0) }
        try {
            server.enqueue(MockResponse().setBody("no"))
            val url = "http://$npub.fips:${server.port}/"
            fun read(route: FakeRoute) = (MeshSiteFetcher({ error("port 80 only") }, retryWindowMs = 200, retryPauseMs = 50, portRoute = route)
                .fetch(npub, url, "GET", isMain = true) as Reply.Page).html
            // Up when the request starts, gone once the node has been told about the npub.
            val gone = FakeRoute(ip("127.0.0.1"))
            gone.onAddress = { gone.sockets = null }
            assertTrue(read(gone).contains(title))
            assertEquals(listOf(npub), gone.asked)
            // Gone after the last look: a socket bound to the dead network can't be made, and no other kind is.
            val dead = FakeRoute(ip("127.0.0.1"), DeadNetwork)
            assertTrue(read(dead).contains(FipsUrl.htmlEscaped(MeshPage.OtherPortSilent.title)))
            assertTrue("a fresh look each time", dead.forgot > 0)
            assertEquals("the site was never dialed another way", 0, server.requestCount)
        } finally {
            server.shutdown()
        }
    }

    /** What `Network.socketFactory` does once its network is gone. */
    private object DeadNetwork : SocketFactory() {
        private fun gone(): Nothing = throw SocketException("Binding socket to network 100 failed: ENONET (Machine is not on the network)")
        override fun createSocket(): Socket = gone()
        override fun createSocket(host: String?, port: Int): Socket = gone()
        override fun createSocket(host: String?, port: Int, localHost: InetAddress?, localPort: Int): Socket = gone()
        override fun createSocket(host: InetAddress?, port: Int): Socket = gone()
        override fun createSocket(address: InetAddress?, port: Int, localAddress: InetAddress?, localPort: Int): Socket = gone()
    }

    @Test fun theNodeDnsQueryAndItsAnswerRoundTrip() {
        val q = MeshPortRoute.dnsQuery("$npub.fips", 0x1234)
        assertEquals(0x12, q[0].toInt()); assertEquals(0x34, q[1].toInt())
        val own = MeshPortRoute.fipsAddress(npub)!!
        val reply = answer(q, own)
        assertEquals(listOf<InetAddress>(own), MeshPortRoute.dnsAnswers(reply, reply.size, 0x1234))
        assertTrue("another id is not our answer", MeshPortRoute.dnsAnswers(reply, reply.size, 0x1235).isEmpty())
        assertTrue("a short packet", MeshPortRoute.dnsAnswers(reply, 20, 0x1234).isEmpty())
        val nx = reply.copyOf().also { it[3] = 3 }
        assertTrue("NXDOMAIN", MeshPortRoute.dnsAnswers(nx, nx.size, 0x1234).isEmpty())
    }

    /** Stands in for FIPS Node's network: [bound] counts the sockets put on it, [gone] is the network taken down. */
    private class FakeLink(var gone: Boolean = false) : MeshTunnel.Link {
        var bound = 0
        override val sockets: SocketFactory = SocketFactory.getDefault()
        override fun bind(socket: DatagramSocket) {
            if (gone) throw SocketException("Binding socket to network 100 failed: ENONET")
            bound++
        }
    }

    /** A `.fips` responder on loopback that counts what it is asked. */
    private inner class Responder : AutoCloseable {
        private val dns = DatagramSocket(0, ip("::1"))
        val at = InetSocketAddress(ip("::1"), dns.localPort)
        val asked = AtomicInteger()
        private val t = thread {
            val buf = ByteArray(512)
            try {
                while (true) {
                    val p = DatagramPacket(buf, buf.size)
                    dns.receive(p)
                    asked.incrementAndGet()
                    val r = answer(buf.copyOf(p.length), MeshPortRoute.fipsAddress(npub)!!)
                    dns.send(DatagramPacket(r, r.size, p.socketAddress))
                }
            } catch (_: SocketException) { /* closed */ }
        }
        override fun close() { dns.close(); t.join(3000) }
    }

    @Test fun theSitesKeyIsAskedOnTheTunnelsOwnNetworkOrNotAtAll() {
        val own = MeshPortRoute.fipsAddress(npub)!!
        Responder().use { dns ->
            val up = FakeLink()
            assertTrue(MeshPortRoute.prime(npub, own, up, dns.at))
            assertEquals("its socket was put on the tunnel", 1, up.bound)
            assertEquals(1, dns.asked.get())
            assertFalse("the tunnel went", MeshPortRoute.prime(npub, own, FakeLink(gone = true), dns.at))
            assertEquals("nothing was sent another way", 1, dns.asked.get())
            assertFalse("an answer for another address isn't taken", MeshPortRoute.prime(npub, ip("fd32:1::5"), up, dns.at))
        }
    }

    @Test fun eachSiteIsAskedOncePerTunnel() {
        val own = MeshPortRoute.fipsAddress(npub)!!
        Responder().use { dns ->
            var link: MeshTunnel.Link? = null
            val route = MeshPortRoute.Live(dns.at) { link }
            assertNull(route.tunnel())
            assertEquals(own, route.address(npub))
            assertEquals("no tunnel: nobody is asked", 0, dns.asked.get())
            link = FakeLink()
            repeat(2) { assertEquals(own, route.address(npub)) }
            assertEquals(1, dns.asked.get())
            link = FakeLink()
            route.address(npub)
            assertEquals("FIPS Node started again", 2, dns.asked.get())
            route.forget(npub)
            route.address(npub)
            assertEquals("the site didn't answer", 3, dns.asked.get())
        }
    }

    @Test fun anotherPortIsReadAtTheFdAddressUnderItsOwnName() {
        val server = MockWebServer().apply { start(ip("127.0.0.1"), 0) }
        try {
            server.enqueue(MockResponse().setBody("<h1>8080</h1>").setHeader("Content-Type", "text/html"))
            // The stand-in route answers loopback for the npub, where the server listens.
            val route = FakeRoute(ip("127.0.0.1"))
            val f = MeshSiteFetcher({ error("port 80 only") }, retryWindowMs = 300, retryPauseMs = 50, portRoute = route)
            val site = "http://$npub.fips:${server.port}/fips/?a=1#frag"
            val reply = f.fetch(npub, site, "GET", isMain = true) as Reply.Body
            val req = server.takeRequest(2, TimeUnit.SECONDS)!!
            assertEquals("/fips/?a=1", req.path)
            assertEquals("$npub.fips:${server.port}", req.getHeader("Host"))
            assertTrue(reply.headers["Content-Security-Policy"]!!.contains("connect-src http://$npub.fips:${server.port};"))
            assertEquals("<h1>8080</h1>", reply.stream.readBytes().decodeToString())
            assertEquals(listOf(npub), route.asked)
        } finally {
            server.shutdown()
        }
    }

    @Test fun withoutATunnelItSaysThePortNeedsFipsNodeAndWithOneThatNothingAnswered() {
        val title = FipsUrl.htmlEscaped(MeshPage.OtherPort.title)
        val none = MeshSiteFetcher({ error("port 80 only") }, portRoute = FakeRoute(ip("127.0.0.1"), sockets = null))
        val page = none.fetch(npub, "http://$npub.fips:8080/", "GET", isMain = true) as Reply.Page
        assertTrue(page.html.contains(title))
        assertEquals(Reply.Fail, none.fetch(npub, "http://$npub.fips:8080/a.css", "GET", isMain = false))

        val server = MockWebServer().apply { start(ip("127.0.0.1"), 0) }
        try {
            repeat(20) { server.enqueue(MockResponse().setSocketPolicy(SocketPolicy.DISCONNECT_AT_START)) }
            val route = FakeRoute(ip("127.0.0.1"))
            val f = MeshSiteFetcher({ error("port 80 only") }, retryWindowMs = 300, retryPauseMs = 50, portRoute = route)
            val down = f.fetch(npub, "http://$npub.fips:${server.port}/", "GET", isMain = true) as Reply.Page
            assertTrue(down.html.contains(FipsUrl.htmlEscaped(MeshPage.OtherPortSilent.title)))
            assertFalse("FIPS Node is on: nobody is told to turn it on", down.html.contains("turn FIPS on"))
            assertEquals("it may have been sent: never again", 1, server.requestCount)
            assertEquals("the next ask tells the node afresh", 1, route.forgot)
        } finally {
            server.shutdown()
        }
    }

    private class FakeRoute(val address: InetAddress, var sockets: SocketFactory? = SocketFactory.getDefault()) : MeshSiteFetcher.PortRoute {
        val asked = mutableListOf<String>()
        var forgot = 0
        var onAddress: () -> Unit = {}
        override fun tunnel() = sockets
        override fun address(npub: String): InetAddress { asked += npub; onAddress(); return address }
        override fun forget(npub: String) { forgot++ }
    }

    /** A responder's AAAA reply to [query]: the question echoed, one compressed-name answer. */
    private fun answer(query: ByteArray, address: InetAddress): ByteArray {
        val out = java.io.ByteArrayOutputStream()
        out.write(query, 0, 2)
        out.write(0x84); out.write(0x00) // response, authoritative, no error
        out.write(0); out.write(1); out.write(0); out.write(1); repeat(4) { out.write(0) }
        out.write(query, 12, query.size - 12)
        out.write(0xc0); out.write(12)
        out.write(0); out.write(28); out.write(0); out.write(1)
        out.write(0); out.write(0); out.write(0x01); out.write(0x2c)
        out.write(0); out.write(16)
        out.write(address.address)
        return out.toByteArray()
    }
}
