package com.nostrvault.service.nsitehost

import com.nostrvault.data.remote.LookupSocketPool
import com.nostrvault.data.remote.RelayConnection
import com.nostrvault.data.remote.WebSocketClient.ConnectionState
import com.nostrvault.relay.RelayForegroundService.RelayStatus
import java.io.File
import java.util.concurrent.CopyOnWriteArrayList
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** The app opened cold: the page is there before this phone's Vault answers, through the real lookup pool. */
class NsiteColdStartTest {
    @get:Rule val tmp = TemporaryFolder()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val own = "ws://127.0.0.1:3355"
    private val other = "wss://relay.example.com"

    /** The Vault's port is open. */
    @Volatile private var listening = false
    private val dialled = CopyOnWriteArrayList<String>()

    private inner class Socket(url: String) : RelayConnection {
        private val up = listening && url == own
        override val messages = MutableSharedFlow<String>(extraBufferCapacity = 64)
        override val connectionState = MutableStateFlow(ConnectionState.DISCONNECTED)
        override fun connect() { if (up) connectionState.value = ConnectionState.CONNECTED }
        override fun disconnect() { connectionState.value = ConnectionState.DISCONNECTED }
        override fun send(message: String): Boolean {
            if (!message.startsWith("[\"REQ\"")) return true
            val id = message.split('"')[3]
            return messages.tryEmit("""["EVENT","$id",{}]""") && messages.tryEmit("""["EOSE","$id"]""")
        }
    }

    private val pool = LookupSocketPool(scope, { url -> dialled += url; Socket(url) })
    private val on = MutableStateFlow(false)
    private val up = MutableStateFlow(false)

    /** Holds an ask open, for one that is still running when the Vault comes up. */
    @Volatile private var hold: CompletableDeferred<Unit>? = null
    private val site = NsiteHostLogic.Manifest("blog", null, ver("b"))

    private fun host(): NsiteHost {
        val files = FakeVault(tmp.newFolder())
        val vault = object : NsiteVault by files {
            override suspend fun manifests(account: String): List<NsiteHostLogic.Manifest> {
                val got = LiveNsiteVault.askOwn(pool, own, listOf("{}")) { msg, _, into -> if ("EVENT" in msg) into["b"] = JsonObject(emptyMap()) }
                hold?.await()
                return got.map { site }
            }
        }
        return NsiteHost(FakeNode(), vault, NsiteBookFile(File(tmp.newFolder(), "sites.json")), { ME }, on, scope, vaultUp = up)
    }

    private fun NsiteHost.names() = view.value.book.sites.map { it.name }

    /** Someone else's lookup, refused: the relay waits two minutes. */
    private fun refuse(url: String) = runBlocking { pool.query(url, "x", listOf("{}"), 1_000) {} }.also { assertTrue(pool.isCoolingDown(url)) }

    @After fun tearDown() = scope.cancel()

    @Test
    fun `the page says it is looking until the Vault answers, then lists the site`() {
        val h = host()
        h.load()
        on.value = true
        h.load()
        Thread.sleep(300)
        assertFalse("never 'No site yet' before the Vault was asked", h.view.value.loaded)
        assertEquals("a Vault still starting isn't dialled", emptyList<String>(), dialled)
        listening = true
        up.value = true
        waitFor("listed") { h.names() == listOf("blog") && h.view.value.loaded }
    }

    @Test
    fun `a wait another lookup started doesn't hide the site, and other relays keep theirs`() {
        val h = host()
        h.load()
        on.value = true
        refuse(own)
        refuse(other)
        listening = true
        up.value = true
        waitFor("listed") { h.names() == listOf("blog") }
        assertTrue("the other relay still waits", pool.isCoolingDown(other))
        assertEquals("and wasn't dialled again", 1, dialled.count { it == other })
    }

    @Test
    fun `a Vault that restarts while it is being asked is asked again`() {
        on.value = true
        up.value = true
        val h = host()
        val first = CompletableDeferred<Unit>().also { hold = it }
        h.load()
        waitFor("asked") { dialled.isNotEmpty() }
        up.value = false
        Thread.sleep(50)
        listening = true
        up.value = true
        Thread.sleep(50)
        hold = null
        first.complete(Unit)
        waitFor("listed") { h.names() == listOf("blog") }
    }

    @Test
    fun `an ask the Vault went down under doesn't say there is no site`() {
        on.value = true
        up.value = true
        val ask = CompletableDeferred<Unit>().also { hold = it }
        val h = host()
        h.load()
        waitFor("asked") { dialled.isNotEmpty() }
        up.value = false
        Thread.sleep(50)
        ask.complete(Unit)
        Thread.sleep(200)
        assertFalse(h.view.value.loaded)
    }

    @Test
    fun `a Vault that is up and holds no site says so`() {
        listening = true
        on.value = true
        up.value = true
        val h = NsiteHost(FakeNode(), FakeVault(tmp.newFolder()), NsiteBookFile(File(tmp.newFolder(), "s.json")), { ME }, on, scope, vaultUp = up)
        h.load()
        waitFor("loaded") { h.view.value.loaded }
        assertEquals(emptyList<String>(), h.names())
    }

    @Test
    fun `this phone's Vault is up once it runs, a relay in its place always`() {
        assertEquals(listOf(RelayStatus.RUNNING), RelayStatus.entries.filter { NsiteHostModule.isUp(it, externalRelay = false) })
        assertTrue(RelayStatus.entries.all { NsiteHostModule.isUp(it, externalRelay = true) })
    }
}
