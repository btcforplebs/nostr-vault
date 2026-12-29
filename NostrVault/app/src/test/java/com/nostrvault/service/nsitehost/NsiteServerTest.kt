package com.nostrvault.service.nsitehost

import java.io.File
import java.net.InetAddress
import java.net.NetworkInterface
import java.net.InetSocketAddress
import java.net.Socket
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** Real connections on 127.0.0.1. */
class NsiteServerTest {
    @get:Rule val tmp = TemporaryFolder()
    private var server: NsiteServer? = null

    @After fun tearDown() { server?.stop() }

    private fun serve(paths: Map<String, String> = mapOf("/index.html" to SHA_A), limits: NsiteServer.Limits = NsiteServer.Limits()): Int {
        File(tmp.root, SHA_A).writeText("one")
        File(tmp.root, SHA_B).writeText("two")
        return NsiteServer(paths, limits) { sha -> File(tmp.root, sha).takeIf { it.isFile } }.also { server = it }.port
    }

    private fun connect(port: Int) = Socket(InetAddress.getByName("127.0.0.1"), port).apply { soTimeout = 5_000 }

    /** Bytes until the end, or the cut. */
    private fun rest(s: Socket): Long {
        var got = 0L
        val buf = ByteArray(64 * 1024)
        runCatching { while (true) { val n = s.getInputStream().read(buf); if (n < 0) break; got += n } }
        return got
    }

    @Test
    fun `serves the manifest's files with their size and type`() {
        val port = serve()
        val reply = ask(port)
        assertTrue(reply, reply.startsWith("HTTP/1.1 200 OK\r\n"))
        assertTrue("Content-Length: 3\r\n" in reply && "Content-Type: text/html; charset=utf-8\r\n" in reply && "nosniff" in reply)
        assertEquals("one", body(reply))
        val head = ask(port, "HEAD / HTTP/1.1\r\n\r\n")
        assertTrue("Content-Length: 3\r\n" in head)
        assertEquals("", body(head))
        assertTrue(ask(port, "GET /$SHA_B HTTP/1.1\r\n\r\n").startsWith("HTTP/1.1 404"))
    }

    @Test
    fun `a file the Vault doesn't hold is a 502, not a hang`() {
        val port = serve(mapOf("/index.html" to "c".repeat(64)))
        assertTrue(ask(port).startsWith("HTTP/1.1 502"))
    }

    @Test
    fun `nothing but 127-0-0-1 is listened on`() {
        val port = serve()
        val others = NetworkInterface.getNetworkInterfaces().toList().flatMap { it.inetAddresses.toList() }.filter { !it.isLoopbackAddress }
        for (at in others) {
            assertFalse("$at", runCatching { Socket().use { it.connect(InetSocketAddress(at, port), 300) } }.isSuccess)
        }
    }

    @Test
    fun `a swap shows the new version on the same port`() {
        val port = serve()
        assertEquals("one", body(ask(port)))
        server!!.swap(mapOf("/index.html" to SHA_B))
        assertEquals("two", body(ask(port)))
    }

    @Test
    fun `visitors over the limit are cut, and a place comes free again`() {
        val port = serve(limits = NsiteServer.Limits(connections = 2))
        val first = connect(port)
        val second = connect(port)
        first.getOutputStream().write("GET".toByteArray())
        second.getOutputStream().write("GET".toByteArray())
        Thread.sleep(100)
        assertEquals("", ask(port))
        first.close()
        waitFor("a place again") { body(ask(port)) == "one" }
        second.close()
    }

    @Test
    fun `a request that never ends is cut`() {
        val port = serve(limits = NsiteServer.Limits(headMs = 200))
        val from = System.nanoTime()
        connect(port).use {
            it.getOutputStream().write("GET / HTTP/1.1\r\n".toByteArray())
            assertEquals(0, rest(it))
        }
        assertTrue((System.nanoTime() - from) / 1_000_000 in 150..3_000)
        assertEquals("a head over 16 KB", "", ask(port, "GET / HTTP/1.1\r\nX: " + "a".repeat(20_000)))
        assertEquals("one", body(ask(port)))
    }

    @Test
    fun `a reader that stalls is cut at the end of its time`() {
        val port = serve(limits = NsiteServer.Limits(connections = 1, lifetimeMs = 400))
        File(tmp.root, SHA_A).writeBytes(ByteArray(64 shl 20))
        connect(port).use {
            it.getOutputStream().write("GET / HTTP/1.1\r\n\r\n".toByteArray())
            Thread.sleep(800)
            File(tmp.root, SHA_A).writeText("one")
            waitFor("the place is free") { body(ask(port)) == "one" }
        }
    }

    @Test
    fun `stop cuts a running download and a waiting visitor`() {
        val port = serve()
        val size = 64L shl 20
        File(tmp.root, SHA_A).writeBytes(ByteArray(size.toInt()))
        val running = connect(port)
        val waiting = connect(port)
        running.getOutputStream().write("GET / HTTP/1.1\r\n\r\n".toByteArray())
        assertTrue(running.getInputStream().read() >= 0)
        server!!.stop()
        runCatching { waiting.getOutputStream().write("GET / HTTP/1.1\r\n\r\n".toByteArray()) }
        assertEquals("asked after off", 0, rest(waiting))
        assertTrue("the download stops", rest(running) < size / 2)
        assertFalse(runCatching { connect(port).close() }.isSuccess)
    }
}
