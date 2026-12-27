package com.nostrvault.service.nsitehost

import java.io.File
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** The whole of hosting but Android: a stand-in Vault and FIPS Node, real servers on 127.0.0.1. */
class NsiteHostTest {
    @get:Rule val tmp = TemporaryFolder()
    private val node = FakeNode()
    private val vaultOn = MutableStateFlow(true)
    private val awake = AtomicBoolean()
    private val scopes = mutableListOf<CoroutineScope>()
    private lateinit var vault: FakeVault
    private lateinit var at: File
    @Volatile private var account = ME

    @Before fun setUp() {
        vault = FakeVault(tmp.newFolder())
        vault.put(SHA_A, "one")
        vault.sites = mapOf(ME to listOf(site("", "r"), site("blog", "b")))
        at = tmp.newFolder().resolve("sites.json")
    }

    @After fun tearDown() = scopes.forEach { it.cancel() }

    private fun site(d: String, id: String, time: Long = 1, sha: String = SHA_A, title: String? = null) =
        NsiteHostLogic.Manifest(d, title, ver(id, time, mapOf("/index.html" to sha)))

    /** Each is one run of the app. */
    private fun host(): NsiteHost {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default).also { scopes += it }
        return NsiteHost(node, vault, NsiteBookFile(at), { account }, vaultOn, scope, awake::set)
    }

    private fun loaded() = host().also { runBlocking { it.sync() } }
    private fun NsiteHost.isUp(d: String) = states.value[key(d)] is NsiteRunner.State.Hosting

    @Test
    fun `sites from the Mac are listed, off, each with its port`() {
        val h = loaded()
        assertEquals(listOf("My site" to 8080, "blog" to 12001), h.view.value.shown(ME).map { it.name to it.port })
        assertEquals(emptySet<String>(), h.view.value.wanted)
        assertEquals(1, h.view.value.held[key("blog")])
        assertEquals("listing opens nothing", emptyList<String>(), node.asked)
    }

    @Test
    fun `several on, and off again shuts one and keeps the other`() {
        val h = loaded()
        h.setOn(key(""), true)
        h.setOn(key("blog"), true)
        waitFor("both up") { h.isUp("") && h.isUp("blog") }
        assertEquals("one", node.visit(8080))
        waitFor("awake") { awake.get() }
        h.setOn(key(""), false)
        waitFor("one down") { 8080 !in node.open && key("") !in h.states.value }
        assertEquals("one", node.visit(12001))
        h.setOn(key("blog"), false)
        waitFor("FIPS Node let go, phone may sleep") { node.closed > 0 && !awake.get() && node.open.isEmpty() }
    }

    @Test
    fun `an eighth site is refused in words`() {
        vault.sites = mapOf(ME to (1..8).map { site("s$it", "v$it") })
        val h = loaded()
        (1..8).forEach { h.setOn(key("s$it"), true) }
        assertEquals(7, h.view.value.wanted.size)
        assertEquals("7 sites can be on at once. Turn one off first.", h.view.value.problem)
        assertFalse(h.view.value.book.site(key("s8"))!!.on)
    }

    @Test
    fun `a missing node is said on the site, which comes back by itself`() {
        for (why in NsiteNode.Why.entries) {
            node.found = NsiteNode.Found.Missing(why)
            val h = loaded()
            h.setOn(key("blog"), true)
            waitFor(why.name) { h.states.value[key("blog")] == NsiteRunner.State.Down(why.line) }
            node.found = NsiteNode.Found.Up(FakeNode.NPUB, "fd00::1", 1)
            h.look()
            waitFor("back") { h.isUp("blog") }
            h.setOn(key("blog"), false)
            waitFor("down") { node.open.isEmpty() }
            scopes.forEach { it.cancel() }
        }
    }

    @Test
    fun `sites go down with the Vault and come back with it`() {
        val h = loaded()
        h.setOn(key("blog"), true)
        waitFor("up") { h.isUp("blog") }
        vaultOn.value = false
        waitFor("down") { h.states.value[key("blog")] == NsiteRunner.State.Down(NsiteHost.VAULT_OFF) && node.open.isEmpty() }
        vaultOn.value = true
        waitFor("back") { h.isUp("blog") }
    }

    @Test
    fun `after a restart nothing is up unless asked`() {
        val h = loaded()
        h.setOn(key("blog"), true)
        waitFor("up") { h.isUp("blog") }
        scopes.forEach { it.cancel() }
        node.open.clear()
        node.asked.clear()

        val plain = host()
        plain.appOpened()
        Thread.sleep(300)
        assertEquals(emptyList<String>(), node.asked)
        // The switch left on in the first run isn't on now, so it isn't taken along.
        plain.setStartWithApp(true)
        assertEquals(emptyList<NsiteSite>(), plain.view.value.book.toStart)
        plain.setOn(key("blog"), true)
        waitFor("up") { plain.isUp("blog") }
        scopes.forEach { it.cancel() }
        node.asked.clear()

        val asked = host()
        asked.appOpened()
        waitFor("starts with the app") { asked.isUp("blog") }
        asked.setOn(key("blog"), false)
        asked.appOpened()
        Thread.sleep(300)
        assertFalse("only once per start", asked.isUp("blog"))
    }

    @Test
    fun `a new version waits for all its files, then swaps with the port open`() = runBlocking {
        val h = loaded()
        h.setOn(key("blog"), true)
        waitFor("up") { h.isUp("blog") }
        node.asked.clear()
        vault.sites = mapOf(ME to listOf(site("blog", "b2", 2, SHA_B, title = "Diary")))
        h.sync()
        assertEquals(NsiteHost.Coming(0, 1), h.view.value.coming[key("blog")])
        assertEquals("one", node.visit(12001))
        vault.put(SHA_B, "two")
        h.sync()
        assertEquals("two", node.visit(12001))
        assertEquals("Diary", h.view.value.book.site(key("blog"))!!.name)
        assertEquals(null, h.view.value.coming[key("blog")])
        assertEquals("the port never shut", emptyList<String>(), node.asked)
        vault.sites = mapOf(ME to listOf(site("blog", "b", 1)))
        h.sync()
        assertEquals("never back", "two", node.visit(12001))
    }

    private fun deletes(d: String, at: Long = 1, account: String = ME) =
        mapOf(account to listOf(NsiteHostLogic.Deletion(at, emptySet(), setOf(NsiteHostLogic.address(account, d)))))

    @Test
    fun `a deleted site goes down and off the list, and keeps its port if it comes back`() = runBlocking {
        val h = loaded()
        h.setOn(key("blog"), true)
        waitFor("up") { h.isUp("blog") }
        vault.sites = mapOf(ME to listOf(site("", "r")))
        h.sync()
        assertTrue("not in the answer is not deleted", h.isUp("blog"))
        vault.deleted = deletes("blog", at = 0)
        h.sync()
        assertTrue("a delete from before this version", h.isUp("blog"))
        vault.deleted = deletes("blog")
        h.sync()
        assertFalse(h.isUp("blog"))
        assertFalse(12001 in node.open)
        assertEquals(listOf(key("")), h.view.value.shown(ME).map { it.key })
        assertEquals("gone after a restart too", listOf(key("")), loaded().view.value.book.sites.map { it.key })
        vault.sites = mapOf(ME to listOf(site("", "r"), site("shop", "s"), site("blog", "b2", 2)))
        h.sync()
        assertEquals(12001, h.view.value.book.site(key("blog"))!!.port)
        assertEquals(12002, h.view.value.book.site(key("shop"))!!.port)
        assertFalse("off when it comes back", h.isUp("blog"))
    }

    @Test
    fun `another account's deleted site that is still on goes down too`() = runBlocking {
        val h = loaded()
        h.setOn(key("blog"), true)
        waitFor("up") { h.isUp("blog") }
        account = OTHER
        vault.sites = emptyMap()
        vault.deleted = deletes("blog")
        h.sync()
        assertFalse(h.isUp("blog"))
        assertEquals(null, h.view.value.book.site(key("blog")))
    }

    @Test
    fun `another account's sites are its own`() {
        val h = loaded()
        h.setOn(key("blog"), true)
        account = OTHER
        vault.sites = vault.sites + (OTHER to listOf(site("", "o")))
        runBlocking { h.sync() }
        assertEquals("one that is on stays in sight", setOf(key("blog"), key("", OTHER)), h.view.value.shown(OTHER).map { it.key }.toSet())
        assertEquals(12002, h.view.value.book.site(key("", OTHER))!!.port)
        assertEquals(setOf(key(""), key("blog")), h.view.value.shown(ME).map { it.key }.toSet())
    }

    @Test
    fun `a list that can't be read turns hosting off and is left as it is`() {
        at.writeText("{broken")
        val h = loaded()
        assertEquals(NsiteBookFile.UNREADABLE, h.view.value.problem)
        h.setOn(key("blog"), true)
        h.setStartWithApp(true)
        h.appOpened()
        Thread.sleep(200)
        assertEquals("{broken", at.readText())
        assertEquals(emptyList<String>(), node.asked)
    }

    @Test
    fun `a Vault that fails to answer breaks nothing`() {
        vault.fails = true
        val h = host()
        h.load()
        waitFor("asked") { h.view.value.loaded && vault.asks > 0 }
        vault.fails = false
        h.load()
        waitFor("listed") { h.view.value.book.sites.size == 2 }
        assertTrue(h.view.value.problem == null)
    }
}
