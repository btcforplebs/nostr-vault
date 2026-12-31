package com.nostrvault.service

import android.content.Context
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.local.CredentialStore
import com.nostrvault.data.local.ProfilePageCache
import com.nostrvault.relay.HavenBridge
import com.nostrvault.relay.HavenConfig
import com.nostrvault.service.audio.ValueStreamService
import com.nostrvault.service.groups.GroupService
import com.nostrvault.setup.IdentityInput
import com.nostrvault.setup.IdentityKeys
import com.nostrvault.ui.screens.settings.AccountAdder
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.unmockkObject
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.withTimeoutOrNull
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files

/**
 * A removal the app was killed in the middle of is finished at the next start: the account's key and messages go.
 * Only for an account someone removed, and never one that was added back. Every key here is made up.
 */
class AccountRemoverTest {
    // Other keys in each run: which accounts were removed is remembered for the whole process (DMAccountFiles).
    private fun key() = List(64) { "0123456789abcdef".random() }.joinToString("")
    private fun npub(hex: String) = HavenBridge.encodeNpub(hex)!!
    private val owner = key()
    private val other = key()
    private val gone = key()
    private val secret = "c3".repeat(32)

    private val filesDir: File = Files.createTempDirectory("account-remover").toFile()
    private val context = mockk<Context>(relaxed = true) { every { filesDir } returns this@AccountRemoverTest.filesDir }
    private val note = File(filesDir, AccountRemovals.FILE)

    private class Killed : RuntimeException("killed")
    /** The step the app is killed at. */
    private var killAt = ""
    private fun step(name: String) { if (killAt == name) throw Killed() }

    private val byNpub = mutableMapOf<String, String>()
    private val byHex = mutableMapOf<String, String>()
    private val unreadable = MutableStateFlow(false)
    private val credentials = mockk<CredentialStore>(relaxed = true) {
        every { unreadable } returns this@AccountRemoverTest.unreadable
        every { getCredentialHexKey(any()) } answers { byNpub[firstArg()] }
        every { getNsec(any()) } answers { byHex[firstArg()] }
        every { storeCredentialHexKey(any(), any()) } answers { step("key stored"); byNpub[secondArg()] = firstArg(); true }
        every { saveNsec(any(), any()) } answers { byHex[secondArg()] = firstArg(); true }
        every { deleteCredentialHexKey(any()) } answers { step("first key"); byNpub.remove(firstArg<String>()); true }
        every { deleteKeychainPassword(any()) } returns true
        every { deleteNsec(any()) } answers { step("second key"); byHex.remove(firstArg<String>()); true }
    }

    /** The app from one start to the next: everything but the disk and the key store is new. */
    private inner class Run {
        val store = ConfigStore(context).apply {
            secretVault = object : ConfigStore.SecretVault {
                override fun read(account: String): String? = null
                override fun write(account: String, value: String) = true
                override fun delete(account: String) = true
            }
            keyVault = object : ConfigStore.KeyVault {
                override fun read(hexPubkey: String): String? = null
                override fun write(hexKey: String, hexPubkey: String) = true
                override fun forgetOwner(hexPubkey: String?, npub: String) {}
            }
            reload()
        }
        private val dms = mockk<DMService>(relaxed = true) {
            every { configStore } returns store
            every { scope } returns CoroutineScope(Dispatchers.IO)
            every { switchSaveJob } returns null
            every { forgetting } returns null
        }
        val groups = mockk<GroupService>(relaxed = true) { coEvery { forgetAccount(any()) } answers { step("groups") } }
        private val stream = mockk<ValueStreamService>(relaxed = true) { every { forgetAccount(any()) } answers { step("stream") } }
        val remover = AccountRemover(context, store, credentials, groups, { stream }, { step("messages"); dms })
        val listed get() = store.config.value.accountNpubs
        fun change(how: (HavenConfig) -> HavenConfig) = runBlocking { store.updateAsync(how) }
        fun remove(hex: String) = runCatching { runBlocking { remover.remove(npub(hex)) } }
        fun start() = apply { runBlocking { remover.finishCutOff() } }
        fun addBack() = runBlocking {
            AccountAdder(store, credentials, beforeNewKey = remover::keepKey).add(IdentityInput.SecretKey(HavenBridge.encodeNsec(secret)!!))
        }
    }

    private lateinit var app: Run

    @Before fun setUp() {
        mockkObject(IdentityKeys, ProfilePageCache.shared)
        every { IdentityKeys.publicKey(any()) } returns gone
        every { ProfilePageCache.shared.forget(any()) } answers { step("profiles") }
        app = Run()
        app.change { it.copy(ownerNpub = npub(owner), accountNpubs = listOf(npub(other), npub(gone)), accountSigningModes = emptyMap()) }
        for (hex in listOf(owner, other, gone)) {
            byNpub[npub(hex)] = secret
            byHex[hex] = secret
            messages(hex).writeText("[]")
        }
    }

    @After fun tearDown() {
        unmockkObject(IdentityKeys, ProfilePageCache.shared)
        filesDir.deleteRecursively()
    }

    private fun messages(hex: String) = File(filesDir, "dm_cache_$hex.json")
    /** What is left of [hex]: its two keys and its messages. */
    private fun left(hex: String) = listOf(npub(hex) in byNpub, hex in byHex, messages(hex).exists()).count { it }

    private fun assertOnlyThatOneGone(why: String, run: Run) {
        assertEquals(why, listOf(3, 3, 0), listOf(owner, other, gone).map(::left))
        assertEquals(why, listOf(npub(other)), run.listed)
        assertTrue("$why: nothing left to finish", !note.exists())
    }

    @Test fun `a removal takes the keys and messages, and leaves no note`() {
        assertTrue(app.remove(gone).isSuccess)
        assertOnlyThatOneGone("removed", app)
        assertOnlyThatOneGone("after the next start", Run().start())
    }

    @Test fun `a removal takes the log of sent zaps, and only that account's`() {
        fun zaps(hex: String) = File(filesDir, "${SentZapLog.FOLDER}/$hex.json")
        for (hex in listOf(other, gone)) zaps(hex).apply { parentFile!!.mkdirs(); writeText("[]") }
        app.remove(gone)
        assertEquals(listOf(true, false), listOf(other, gone).map { zaps(it).exists() })
    }

    @Test fun `killed at any step, the next start finishes it`() {
        for (at in listOf("messages", "groups", "stream", "first key", "second key", "profiles")) {
            app = Run()
            app.change { it.copy(accountNpubs = listOf(npub(other), npub(gone))) }
            byNpub[npub(gone)] = secret; byHex[gone] = secret
            killAt = at
            assertTrue(at, app.remove(gone).isFailure)
            assertTrue("$at: noted", note.exists())
            // Killed at the same step again while finishing.
            assertTrue(at, runCatching { Run().start() }.isFailure)
            killAt = ""
            assertOnlyThatOneGone(at, Run().start())
            assertOnlyThatOneGone("$at, once more", Run().start())
            DMAccountFiles.allowWriting(gone, HavenConfig(ownerNpub = npub(gone)))
            messages(gone).writeText("[]")
        }
    }

    @Test fun `killed before the list was saved without it, the account stays whole`() {
        // The note is written first, so this is all there is on the disk then.
        note.writeText("[\"${npub(gone)}\"]")
        val next = Run().start()
        assertEquals(listOf(3, 3, 3), listOf(owner, other, gone).map(::left))
        assertEquals(listOf(npub(other), npub(gone)), next.listed)
        assertTrue(!note.exists())
    }

    @Test fun `added back after a kill, it keeps its new key at every later start`() {
        killAt = "messages"
        app.remove(gone)
        killAt = ""
        // Added back before the unfinished removal was looked at.
        val next = Run()
        assertNull(next.addBack())
        next.start()
        runBlocking { next.store.save() }
        assertEquals(2, listOf(npub(gone) in byNpub, gone in byHex).count { it })
        Run().start()
        assertEquals(2, listOf(npub(gone) in byNpub, gone in byHex).count { it })
    }

    @Test fun `killed while it is added back, nothing of it is deleted`() {
        killAt = "messages"
        app.remove(gone)
        killAt = "key stored"
        assertTrue(runCatching { Run().addBack() }.isFailure)
        killAt = ""
        byHex[gone] = "new"
        Run().start()
        assertEquals("new", byHex[gone])
    }

    @Test fun `added back while the removal still runs, the new key stays`() = runBlocking {
        val reached = CompletableDeferred<Unit>(); val goOn = CompletableDeferred<Unit>()
        coEvery { app.groups.forgetAccount(any()) } coAnswers { reached.complete(Unit); goOn.await() }
        val removing = launch(Dispatchers.Default) { app.remover.remove(npub(gone)) }
        reached.await()
        val adding = launch(Dispatchers.Default) { app.addBack() }
        // Time enough to store the key, if nothing held it back.
        withTimeoutOrNull(500) { while (adding.isActive) delay(10) }
        goOn.complete(Unit)
        removing.join(); adding.join()
        assertEquals(listOf(npub(other), npub(gone)), app.listed)
        assertEquals("both keys", listOf(secret, secret), listOf(byNpub[npub(gone)], byHex[gone]))
        assertTrue(!note.exists())
    }

    @Test fun `leaving the screen doesn't stop it`() = runBlocking {
        val reached = CompletableDeferred<Unit>(); val goOn = CompletableDeferred<Unit>()
        coEvery { app.groups.forgetAccount(any()) } coAnswers { reached.complete(Unit); goOn.await() }
        val screen = launch(Dispatchers.Default) { app.remover.remove(npub(gone)) }
        reached.await()
        screen.cancel()
        goOn.complete(Unit)
        screen.cancelAndJoin()
        assertOnlyThatOneGone("left", app)
    }

    @Test fun `when it isn't certain, nothing is deleted, and it is looked at again`() {
        killAt = "messages"
        app.remove(gone)
        killAt = ""
        val saved = app.store.config.value
        fun kept(why: String, change: (HavenConfig) -> HavenConfig = { it }, before: () -> Unit = {}, after: () -> Unit = {}) {
            before()
            val run = Run()
            run.change(change)
            run.start()
            assertEquals(why, 3, left(gone))
            assertTrue("$why: still noted", note.exists())
            after()
            run.change { saved }
        }
        kept("no owner", { it.copy(ownerNpub = "") })
        kept("an account that can't be read", { it.copy(accountNpubs = it.accountNpubs + "npub1broken") })
        kept("its signer is still saved", { it.copy(accountSigningModes = mapOf(npub(gone) to "nip46")) })
        kept("the key store doesn't open", before = { unreadable.value = true }, after = { unreadable.value = false })
        val aside = File(filesDir, "nostrvault_config.json.unreadable-1")
        kept("an unreadable list was set aside", before = { aside.writeText("{") }, after = { aside.delete() })
        assertOnlyThatOneGone("and then it is finished", Run().start())
    }

    @Test fun `a key left without a note, or a note that can't be read, deletes nothing`() {
        app.change { it.copy(accountNpubs = listOf(npub(other))) }
        Run().start()
        assertEquals(3, left(gone))
        note.writeText("[\"${npub(gone)}")
        Run().start()
        assertEquals(3, left(gone))
    }

    @Test fun `the owner added under a second name keeps everything`() {
        app.change { it.copy(ownerNpub = owner, accountNpubs = listOf(npub(owner), npub(other))) }
        assertTrue(app.remove(owner).isSuccess)
        assertEquals(3, left(owner))
        Run().start()
        assertEquals(3, left(owner))
    }

    @Test fun `a key that couldn't be deleted is tried again at the next start`() {
        every { credentials.deleteNsec(gone) } returns false
        app.remove(gone)
        assertTrue(gone in byHex && note.exists())
        every { credentials.deleteNsec(gone) } answers { byHex.remove(gone); true }
        assertOnlyThatOneGone("next start", Run().start())
    }

    /** A full disk: the list can't be written, whatever else can. */
    private fun fullDisk(on: Boolean) = File(filesDir, "nostrvault_config.json.tmp").let { if (on) it.mkdir() else it.delete() }

    @Test fun `when the list can't be saved without it, its key, messages and the note stay`() {
        fullDisk(true)
        app.remove(gone)
        assertEquals("nothing deleted", listOf(3, 3, 3), listOf(owner, other, gone).map(::left))
        assertTrue("noted", note.exists())
        fullDisk(false)
        val next = Run().start()
        assertEquals("whole at the next start", listOf(npub(other), npub(gone)), next.listed)
        assertEquals(3, left(gone))
    }

    @Test fun `when a later save goes through, the next start finishes it`() {
        fullDisk(true)
        app.remove(gone)
        fullDisk(false)
        assertTrue(runBlocking { app.store.save() })
        assertOnlyThatOneGone("next start", Run().start())
    }

    @Test fun `added back to look at while the removal runs, a key added then stays`() = runBlocking {
        val reached = CompletableDeferred<Unit>(); val goOn = CompletableDeferred<Unit>()
        coEvery { app.groups.forgetAccount(any()) } coAnswers { reached.complete(Unit); goOn.await() }
        val removing = launch(Dispatchers.Default) { app.remover.remove(npub(gone)) }
        reached.await()
        app.store.updateAsync { it.copy(accountNpubs = it.accountNpubs + npub(gone)) }
        val adding = launch(Dispatchers.Default) { app.addBack() }
        withTimeoutOrNull(500) { while (adding.isActive) delay(10) }
        goOn.complete(Unit)
        removing.join(); adding.join()
        assertEquals("both keys", listOf(secret, secret), listOf(byNpub[npub(gone)], byHex[gone]))
        assertTrue(!note.exists())
    }

    @Test fun `its web of trust files and its secrets in a set-aside list go too`() {
        val trust = File(filesDir, "relay_data").apply { mkdirs() }
        fun web(hex: String) = listOf("wot_cache_$hex.json", "wot_links_$hex.json").map { File(trust, it) }
        val shared = File(trust, "wot_cache.json").apply { writeText("{}") }
        (web(gone) + web(other)).forEach { it.writeText("{}") }
        val aside = File(filesDir, "nostrvault_config.json.unreadable-1").apply {
            writeText("""{"accountBunkerConfigs":{"${npub(gone)}":{"bunkerURI":"bunker://gone","secret":"s1"},"${npub(other)}":{"bunkerURI":"bunker://other"}},""")
        }
        assertTrue(app.remove(gone).isSuccess)
        assertTrue(web(gone).none { it.exists() })
        assertTrue(shared.exists() && web(other).all { it.exists() })
        assertTrue("bunker://gone" !in aside.readText() && "bunker://other" in aside.readText())
    }
}
