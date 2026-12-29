package com.nostrvault.service.nsitehost

import java.io.File
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** Real servers on 127.0.0.1 with a stand-in for FIPS Node, as the iPhone's `NsiteRunnerTests`. */
class NsiteRunnerTest {
    @get:Rule val tmp = TemporaryFolder()
    private val node = FakeNode()
    private val up get() = node.found as NsiteNode.Found.Up
    private lateinit var runner: NsiteRunner
    private val sites = NsiteBook().add(ME, "one", "One", ver("1")).add(ME, "two", "Two", ver("2", 1, mapOf("/index.html" to SHA_B))).sites
    private val one = sites[0]
    private val two = sites[1]

    @Before fun setUp() {
        File(tmp.root, SHA_A).writeText("one")
        File(tmp.root, SHA_B).writeText("two")
        runner = NsiteRunner(node) { File(tmp.root, it).takeIf { f -> f.isFile } }
    }

    private fun state(s: NsiteSite) = runner.states.value[s.key]
    private fun isUp(s: NsiteSite) = state(s) is NsiteRunner.State.Hosting

    @Test
    fun `each site comes up on its own port`() = runBlocking {
        runner.serve(up) { sites }
        assertEquals(NsiteRunner.State.Hosting("http://${FakeNode.NPUB}.fips:12002/"), state(two))
        assertEquals(listOf("one", "two"), sites.map { node.visit(it.port) })
        runner.serve(up) { sites }
        assertEquals("asked once each", listOf("listen 12001", "listen 12002"), node.asked)
    }

    @Test
    fun `a stop shuts only its own port`() = runBlocking {
        runner.serve(up) { sites }
        runner.stopUnless(one.key) { false }
        assertNull(state(one))
        assertEquals(setOf(two.port), node.open)
        assertNull(node.visit(one.port))
        assertEquals("two", node.visit(two.port))
    }

    @Test
    fun `a refused port takes down only that site, and is tried again`() = runBlocking {
        node.reply = { if (it == one.port) NsiteNode.Listen.Refused("addr_in_use") else NsiteNode.Listen.Ok }
        runner.serve(up) { sites }
        assertEquals(NsiteRunner.State.Down("FIPS Node refused port 12001 (addr_in_use)."), state(one))
        assertTrue(isUp(two))
        assertNull(node.routes[one.port])
        node.reply = { NsiteNode.Listen.Ok }
        runner.serve(up) { sites }
        assertTrue(sites.all(::isUp))
    }

    @Test
    fun `node gone says why, and a new connection starts everything again`() = runBlocking {
        runner.serve(up) { sites }
        runner.stopAll({ sites.map { it.key } }, "gone")
        assertEquals(NsiteRunner.State.Down("gone"), state(one))
        assertEquals(emptyMap<Int, Int>(), node.routes.toMap())
        runner.serve(up) { sites }
        assertTrue(sites.all(::isUp))
        // FIPS Node came back so fast nobody saw it go: its ports are shut all the same.
        node.open.clear()
        node.routes.clear()
        node.found = up.copy(run = 2)
        runner.serve(up) { sites }
        assertEquals(listOf("one", "two"), sites.map { node.visit(it.port) })
    }

    @Test
    fun `switched off while it starts, it is down at the end`() = runBlocking {
        var wanted = listOf(one)
        val inListen = CompletableDeferred<Unit>()
        val goOn = CompletableDeferred<Unit>()
        node.during = { inListen.complete(Unit); goOn.await() }
        val start = launch(Dispatchers.Default) { runner.serve(up) { wanted } }
        inListen.await()
        wanted = emptyList()
        val stop = async(Dispatchers.Default) { runner.stopUnless(one.key) { wanted.isNotEmpty() } }
        goOn.complete(Unit)
        start.join()
        stop.await()
        assertNull(state(one))
        assertEquals(emptySet<Int>(), node.open)
    }

    @Test
    fun `off and on again at once stays up`() = runBlocking {
        runner.serve(up) { sites }
        node.asked.clear()
        runner.stopUnless(one.key) { true }
        assertTrue(isUp(one))
        assertEquals(emptyList<String>(), node.asked)
    }

    @Test
    fun `a start cut off half way leaves nothing open`() = runBlocking {
        val inListen = CompletableDeferred<Unit>()
        node.during = { inListen.complete(Unit); CompletableDeferred<Unit>().await() }
        val start = launch(Dispatchers.Default) { runner.serve(up) { listOf(one) } }
        inListen.await()
        start.cancel()
        start.join()
        assertEquals(listOf("listen 12001", "unlisten 12001"), node.asked)
        assertEquals(emptySet<Int>(), node.open)
    }
}
