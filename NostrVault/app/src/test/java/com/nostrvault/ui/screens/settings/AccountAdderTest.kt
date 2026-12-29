package com.nostrvault.ui.screens.settings

import android.content.Context
import android.util.Log
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.local.CredentialStore
import com.nostrvault.fips.FipsSignerLink
import com.nostrvault.relay.AccountBunkerConfig
import com.nostrvault.relay.HavenBridge
import com.nostrvault.relay.HavenConfig
import com.nostrvault.service.NIP46Service
import com.nostrvault.service.NIP49Service
import com.nostrvault.setup.IdentityInput
import com.nostrvault.setup.IdentityInputText
import com.nostrvault.setup.IdentityKeys
import com.nostrvault.setup.Nip05Lookup
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.mockkStatic
import io.mockk.unmockkObject
import io.mockk.unmockkStatic
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.Collections
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * Add Account takes what sign-in takes. For every kind of input: it is added, the account in use keeps its place,
 * key and signer, a failed or cancelled add leaves nothing, and an account already here is not changed.
 * Every key here is a made-up pattern, not anyone's.
 */
class AccountAdderTest {
    private val filesDir: File = Files.createTempDirectory("account-adder").toFile()
    private val context = mockk<Context>(relaxed = true) { every { filesDir } returns this@AccountAdderTest.filesDir }

    private val ownerHex = "a1".repeat(32)
    private val owner = HavenBridge.encodeNpub(ownerHex)!!
    private val newHex = "b2".repeat(32)
    private val new = HavenBridge.encodeNpub(newHex)!!
    private val newKeyHex = "c3".repeat(32)
    private val newNsec = HavenBridge.encodeNsec(newKeyHex)!!
    private val ownerSigner = "d4".repeat(32)
    private val newSigner = "e5".repeat(32)
    private val link = "bunker://$newSigner?relay=wss://r.example&secret=once"
    private val storedLink = "bunker://$newSigner?relay=wss://r.example"

    /** Go's sessions: one per signer, one of them active. A background login never touches the active one. */
    private class FakeBridge(var answersAs: Map<String, String>) : NIP46Service.Bridge {
        val live = Collections.synchronizedMap(mutableMapOf<String, String>())
        @Volatile var active: String? = null
        val sent = Collections.synchronizedList(mutableListOf<String>())
        val logins = Collections.synchronizedList(mutableListOf<String>())
        /** The app keys the signer has seen: only one of these can sign after a restart. */
        val paired = Collections.synchronizedList(mutableListOf<String>())
        var onDrop: () -> Unit = {}
        var onBackground: () -> Unit = {}
        private fun host(url: String) = url.removePrefix("bunker://").substringBefore("?")
        override fun connect(clientSecretKey: String, bunkerUrl: String): String? {
            logins += bunkerUrl
            val user = answersAs[host(bunkerUrl)] ?: return null
            live[host(bunkerUrl)] = user
            active = host(bunkerUrl)
            return user
        }
        override fun connectBackground(clientSecretKey: String, bunkerUrl: String): String? {
            live[host(bunkerUrl)]?.let { return it }
            sent += bunkerUrl
            onBackground()
            paired += clientSecretKey
            val user = answersAs[host(bunkerUrl)] ?: return null
            live[host(bunkerUrl)] = user
            return user
        }
        override fun activate(signerPubkey: String): String? = live[signerPubkey]?.also { active = signerPubkey }
        override fun drop(signerPubkey: String) {
            onDrop()
            live.remove(signerPubkey)
            if (active == signerPubkey) active = null
        }
        override fun ping() = 0
        override fun signWith(signerPubkey: String, eventJson: String): String? = null
    }

    private val bridge = FakeBridge(mapOf(ownerSigner to ownerHex, newSigner to newHex))
    private val credentialKeys = mutableMapOf<String, String>()
    private val nsecs = mutableMapOf<String, String>()
    private var nsecStoreWorks = true
    private var keysMade = 0
    private val credentials = mockk<CredentialStore>(relaxed = true) {
        every { getCredentialHexKey(any()) } answers { credentialKeys[firstArg()] }
        every { getNsec(any()) } answers { nsecs[firstArg()] }
        every { storeCredentialHexKey(any(), any()) } answers { credentialKeys[secondArg()] = firstArg(); true }
        every { saveNsec(any(), any()) } answers { if (nsecStoreWorks) nsecs[secondArg()] = firstArg(); nsecStoreWorks }
        every { deleteCredentialHexKey(any()) } answers { credentialKeys.remove(firstArg<String>()) != null }
        every { deleteNsec(any()) } answers { nsecs.remove(firstArg<String>()) != null }
    }
    private val store = ConfigStore(context).apply {
        secretVault = object : ConfigStore.SecretVault {
            private val held = Collections.synchronizedMap(mutableMapOf<String, String>())
            override fun read(account: String) = held[account]
            override fun write(account: String, value: String): Boolean { held[account] = value; return true }
            override fun delete(account: String): Boolean { held.remove(account); return true }
        }
        keyVault = object : ConfigStore.KeyVault {
            override fun read(hexPubkey: String): String? = null
            override fun write(hexKey: String, hexPubkey: String) = true
            override fun forgetOwner(hexPubkey: String?, npub: String) {}
        }
    }
    private var nameResult: Nip05Lookup.Result = Nip05Lookup.Result.Found(new)
    private val added = mutableListOf<String>()
    private val adder = AccountAdder(store, credentials, { nameResult }, { added += it })

    @Before fun setUp() {
        mockkObject(HavenBridge)
        mockkObject(IdentityKeys)
        every { IdentityKeys.publicKey(newKeyHex) } returns newHex
        // A new key each time, as Go makes them.
        every { HavenBridge.generateKeypair() } answers {
            "%02x".format(0xf6 - keysMade).repeat(32) + ":" + "%02x".format(0x07 + keysMade++).repeat(32)
        }
        mockkObject(NIP49Service)
        every { NIP49Service.decrypt(any(), any()) } answers {
            if (secondArg<String>() == "right") newKeyHex else error("wrong password")
        }
        NIP46Service.bridge = bridge
        store.reload()
        store.update { it.copy(ownerNpub = owner, accountSigningModes = mapOf(owner to "local")) }
    }

    @After fun tearDown() {
        NIP46Service.disconnectForTest()
        unmockkObject(HavenBridge, IdentityKeys, NIP49Service)
        filesDir.deleteRecursively()
    }

    private val config: HavenConfig get() = store.config.value
    private fun add(raw: String, password: String = "") = runBlocking { adder.add(IdentityInput.parse(raw), password) }

    /** Accounts, keys, signers and sessions, to compare before and after. */
    private fun everything() = listOf(
        config.accountNpubs, config.accountSigningModes, config.accountBunkerConfigs, config.activeOrOwnerNpub(),
        credentialKeys.toMap(), nsecs.toMap(), bridge.live.toMap(), bridge.active, added.toList(),
    )

    private fun assertAdded(mode: String) {
        assertEquals(listOf(new), config.accountNpubs)
        assertEquals(mode, config.accountSigningModes[new])
        assertEquals(listOf(new), added)
        // Added, not switched to.
        assertEquals(owner, config.activeOrOwnerNpub())
        assertEquals("local", config.accountSigningModes[owner])
    }

    private fun assertRefused(message: String?, raw: String, password: String = "") {
        val before = everything()
        assertEquals(message, add(raw, password))
        assertEquals(before, everything())
    }

    // ── Each kind of input ───────────────────────────────────────

    @Test fun `an npub is added to look at`() {
        assertNull(add("nostr:$new"))
        assertAdded("local")
        assertTrue(credentialKeys.isEmpty() && nsecs.isEmpty())
        assertNull(config.bunkerConfig(new))
    }

    @Test fun `a name is looked up and added to look at`() {
        assertNull(add("alice@example.com"))
        assertAdded("local")
        assertTrue(credentialKeys.isEmpty() && nsecs.isEmpty())
    }

    @Test fun `an nsec is added with its key`() {
        assertNull(add(newNsec))
        assertAdded("local")
        assertEquals(mapOf(new to newKeyHex), credentialKeys)
        assertEquals(mapOf(newHex to newKeyHex), nsecs)
    }

    @Test fun `an ncryptsec is added with the key its password opens`() {
        assertNull(add("ncryptsec1abc", "right"))
        assertAdded("local")
        assertEquals(mapOf(new to newKeyHex), credentialKeys)
    }

    @Test fun `a signer link is added with its signer, stored without its spent secret`() {
        assertNull(add(link))
        assertAdded("nip46")
        val saved = config.bunkerConfig(new)!!
        assertEquals(listOf(link), bridge.sent)
        assertEquals(storedLink, saved.bunkerURI)
        assertEquals(newHex, saved.signerPubkey)
        assertEquals("f6".repeat(32) to "07".repeat(32), saved.clientSecretKey to saved.clientPubkey)
        assertTrue(credentialKeys.isEmpty() && nsecs.isEmpty())
    }

    @Test fun `a paired signer app is added the same way`() {
        val request = mockk<NIP46Service.NostrConnectRequest> {
            every { relays } returns listOf("wss://r.example")
            every { clientSecretKey } returns "18".repeat(32)
            every { clientPubkey } returns "29".repeat(32)
        }
        assertNull(runBlocking { adder.addPaired(request, newSigner) })
        assertAdded("nip46")
        assertEquals("18".repeat(32), config.bunkerConfig(new)!!.clientSecretKey)
    }

    // ── A failed add leaves nothing ──────────────────────────────

    @Test fun `what can't be used is refused with sign-in's words`() {
        assertRefused("Paste the npub or nsec version of this key.", "a".repeat(64))
        assertRefused("Paste an npub, name@domain, nsec, or a bunker:// link.", "hello")
        assertRefused(IdentityInputText.INCOMPLETE_KEY, new.dropLast(1))
        assertRefused(IdentityInputText.INCOMPLETE_KEY, newNsec.dropLast(1))
        assertRefused(IdentityInputText.WRONG_PASSWORD, "ncryptsec1abc", "wrong")
        nameResult = Nip05Lookup.Result.Failed("no such name")
        assertRefused(IdentityInputText.nameNotFound("alice@example.com"), "alice@example.com")
    }

    @Test fun `a signer that doesn't answer adds nothing`() {
        bridge.answersAs = mapOf(ownerSigner to ownerHex)
        assertRefused(IdentityInputText.SIGNER_NOT_REACHED, link)
    }

    @Test fun `a FIPS signer link is refused before anything is sent`() {
        assertRefused(FipsSignerLink.NEEDS_NEWER_BUILD, "$link&fips=npub1x&fips_port=80")
        assertTrue(bridge.sent.isEmpty())
    }

    @Test fun `a key the phone can't store adds nothing and keeps no half of it`() {
        nsecStoreWorks = false
        assertRefused(AccountAdder.KEY_NOT_SAVED, newNsec)
    }

    // ── A cancelled add leaves nothing ───────────────────────────

    @Test fun `a cancelled name lookup adds nothing`() = runBlocking {
        val before = everything()
        val asked = CompletableDeferred<Unit>()
        val answer = CompletableDeferred<Nip05Lookup.Result>()
        val slow = AccountAdder(store, credentials, { asked.complete(Unit); answer.await() }, { added += it })
        val job = launch(Dispatchers.Default) { slow.add(IdentityInput.parse("alice@example.com")) }
        asked.await()
        job.cancelAndJoin()
        answer.complete(Nip05Lookup.Result.Found(new))
        assertEquals(before, everything())
    }

    @Test fun `a cancelled encrypted key adds nothing`() = runBlocking {
        val before = everything()
        val started = CountDownLatch(1)
        val finish = CountDownLatch(1)
        every { NIP49Service.decrypt(any(), any()) } answers {
            started.countDown(); finish.await(10, TimeUnit.SECONDS); newKeyHex
        }
        val job = launch(Dispatchers.Default) { adder.add(IdentityInput.parse("ncryptsec1abc"), "right") }
        assertTrue(started.await(10, TimeUnit.SECONDS))
        job.cancel()
        finish.countDown()
        job.join()
        assertEquals(before, everything())
    }

    /** Cancelled while the signer is still thinking; it then says yes. */
    private fun cancelDuringLogin() = runBlocking {
        val started = CountDownLatch(1)
        val finish = CountDownLatch(1)
        bridge.onBackground = { started.countDown(); finish.await(10, TimeUnit.SECONDS) }
        val job = launch(Dispatchers.Default) { adder.add(IdentityInput.parse(link)) }
        assertTrue(started.await(10, TimeUnit.SECONDS))
        job.cancel()
        finish.countDown()
        job.join()
        bridge.onBackground = {}
    }

    @Test fun `a cancelled signer login adds nothing and closes its session`() {
        val before = everything()
        cancelDuringLogin()
        assertEquals(listOf(link), bridge.sent)
        assertEquals(before, everything())
    }

    // ── The account in use signs by bunker ───────────────────────

    private fun ownerOnBunker() {
        val cfg = AccountBunkerConfig("bunker://$ownerSigner?relay=wss://r.example", ownerHex, clientSecretKey = "sk", clientPubkey = "pk")
        store.update { it.copy(accountSigningModes = mapOf(owner to "nip46"), accountBunkerConfigs = mapOf(owner to cfg)) }
        assertEquals(ownerHex, runBlocking { NIP46Service.connectForAccount(cfg, ownerHex) })
        assertOwnerSignerLive()
    }

    private fun assertOwnerSignerLive() {
        assertTrue(NIP46Service.isConnected.value)
        assertEquals(ownerHex, NIP46Service.connectedPubkey)
        assertEquals(ownerSigner, NIP46Service.activeSignerKey)
        assertEquals(ownerSigner, bridge.active)
        assertEquals(ownerHex, bridge.live[ownerSigner])
        assertEquals("nip46", config.accountSigningModes[owner])
    }

    @Test fun `its session survives an add that works, and switching brings the new signer live`() {
        ownerOnBunker()
        assertNull(add(link))
        assertOwnerSignerLive()
        assertEquals(1, bridge.logins.size)

        runBlocking { store.switchActiveAccount(new) }
        assertEquals(new, config.activeOrOwnerNpub())
        assertEquals(newHex, NIP46Service.connectedPubkey)
        assertEquals(newSigner, bridge.active)
        // Taken up from the add, not a second login.
        assertEquals(1, bridge.logins.size)
        runBlocking { store.switchActiveAccount(null) }
        assertEquals(ownerSigner, bridge.active)
        assertEquals(ownerHex, NIP46Service.connectedPubkey)
    }

    @Test fun `its session survives an add that fails`() {
        ownerOnBunker()
        bridge.answersAs = mapOf(ownerSigner to ownerHex)
        assertRefused(IdentityInputText.SIGNER_NOT_REACHED, link)
        assertOwnerSignerLive()
    }

    @Test fun `its session survives an add that is cancelled`() {
        ownerOnBunker()
        val before = everything()
        cancelDuringLogin()
        assertEquals(before, everything())
        assertOwnerSignerLive()
    }

    @Test fun `its own link pasted again sends nothing and keeps the session`() {
        ownerOnBunker()
        assertRefused(AccountAdder.SIGNER_IN_USE, "bunker://$ownerSigner?relay=wss://r.example&secret=two")
        assertTrue(bridge.sent.isEmpty())
        assertOwnerSignerLive()
    }

    // ── Accounts already here ────────────────────────────────────

    @Test fun `an account with a key keeps it, whatever is pasted`() {
        assertNull(add(newNsec))
        for (raw in listOf(new, "alice@example.com", newNsec, link)) assertRefused(AccountAdder.ALREADY_ADDED, raw)
        assertRefused(AccountAdder.ALREADY_ADDED, "ncryptsec1abc", "right")
        assertEquals(mapOf(new to newKeyHex), credentialKeys)
    }

    @Test fun `an account on a bunker or Amber stays on it when its key is pasted`() {
        assertNull(add(link))
        assertRefused(AccountAdder.ALREADY_ADDED, newNsec)
        assertEquals("nip46", config.accountSigningModes[new])

        store.update { it.copy(ownerNpub = new, accountNpubs = emptyList(), accountBunkerConfigs = emptyMap(), accountSigningModes = mapOf(new to "amber")) }
        assertRefused(AccountAdder.ALREADY_ADDED, newNsec)
        assertRefused(AccountAdder.ALREADY_ADDED, new)
    }

    @Test fun `a look-only account gets its key`() {
        assertNull(add(new))
        assertNull(add(newNsec))
        assertEquals(listOf(new), config.accountNpubs)
        assertEquals(mapOf(new to newKeyHex), credentialKeys)
    }

    @Test fun `a look-only Vault account is sent to Import Private Key`() {
        store.update { it.copy(ownerNpub = new, signingMode = "browse", accountSigningModes = mapOf(new to "browse")) }
        assertRefused(AccountAdder.OWNER_NEEDS_IMPORT, newNsec)
    }

    @Test fun `an owner an older config holds as hex counts as here`() {
        store.update { it.copy(ownerNpub = newHex, accountSigningModes = mapOf(newHex to "amber")) }
        assertRefused(AccountAdder.ALREADY_ADDED, new)
    }

    // ── A signer link for an account already here ────────────────

    @Test fun `a look-only account gets its signer, once in the list`() {
        assertNull(add(new))
        assertNull(add(link))
        assertEquals(listOf(new), config.accountNpubs)
        assertEquals("nip46", config.accountSigningModes[new])
        assertEquals(storedLink, config.bunkerConfig(new)!!.bunkerURI)
        // Not the account in use, so its signer waits in the background.
        assertEquals(newHex, bridge.live[newSigner])
        assertNull(bridge.active)
        assertEquals(owner, config.activeOrOwnerNpub())
    }

    @Test fun `a look-only account in use gets its signer live`() {
        assertNull(add(new))
        runBlocking { store.switchActiveAccount(new) }
        assertNull(add(link))
        assertEquals(newSigner, bridge.active)
        assertEquals(newHex, NIP46Service.connectedPubkey)
        // On the session the add opened, not a second login.
        assertTrue(bridge.logins.isEmpty())
        assertEquals(new, config.activeOrOwnerNpub())
    }

    @Test fun `a look-only account gets its signer while a bunker account is in use, and that one keeps its own`() {
        ownerOnBunker()
        assertNull(add(new))
        assertNull(add(link))
        assertOwnerSignerLive()
        assertEquals("nip46", config.accountSigningModes[new])
    }

    @Test fun `the look-only Vault account is sent to its own signer setup`() {
        store.update { it.copy(ownerNpub = new, signingMode = "browse", accountSigningModes = mapOf(new to "browse")) }
        assertRefused(AccountAdder.OWNER_NEEDS_SIGNER, link)
        assertEquals(listOf(link), bridge.sent)
    }

    @Test fun `an account that gets a key while its signer is asked keeps the key`() {
        assertNull(add(new))
        bridge.onBackground = { credentialKeys[new] = newKeyHex }
        assertEquals(AccountAdder.ALREADY_ADDED, add(link))
        assertEquals("local", config.accountSigningModes[new])
        assertNull(config.bunkerConfig(new))
        assertEquals(mapOf(new to newKeyHex), credentialKeys)
        assertTrue(bridge.live.isEmpty())
    }

    @Test fun `a failed or cancelled signer leaves the account look-only`() {
        assertNull(add(new))
        val before = everything()
        cancelDuringLogin()
        assertEquals(before, everything())
        bridge.answersAs = emptyMap()
        assertRefused(IdentityInputText.SIGNER_NOT_REACHED, link)
        assertNull(config.bunkerConfig(new))
    }

    @Test fun `a link with a raw space, bar or percent connects, and its signer is found again`() {
        for (mark in listOf(" ", "|", "50%")) {
            val odd = "bunker://$newSigner?relay=wss://r.example&name=my${mark}phone&secret=once"
            assertNull(mark, add(odd))
            // Sent as pasted.
            assertEquals(odd, bridge.sent.last())
            val saved = config.bunkerConfig(new)!!
            assertEquals(newSigner, NIP46Service.signerKey(saved))
            runBlocking { store.switchActiveAccount(new) }
            assertEquals(newSigner, bridge.active)
            assertTrue(bridge.logins.isEmpty())
            runBlocking { store.removeAccount(new) }
            assertTrue(bridge.live.isEmpty())
        }
    }

    // ── Cancelled, then tried again ──────────────────────────────

    private fun assertSavedKeyIsPaired() {
        assertTrue(config.bunkerConfig(new)!!.clientSecretKey in bridge.paired)
    }

    @Test fun `a retry between the first login and its close saves the key the signer knows`() = runBlocking {
        val loggingIn = CountDownLatch(1)
        val answer = CountDownLatch(1)
        bridge.onBackground = { loggingIn.countDown(); answer.await(10, TimeUnit.SECONDS) }
        val closing = CountDownLatch(1)
        val close = CountDownLatch(1)
        bridge.onDrop = { closing.countDown(); close.await(10, TimeUnit.SECONDS) }
        val first = launch(Dispatchers.Default) { adder.add(IdentityInput.parse(link)) }
        assertTrue(loggingIn.await(10, TimeUnit.SECONDS))
        first.cancel()
        answer.countDown()
        assertTrue(closing.await(10, TimeUnit.SECONDS))

        // Logged in, not closed yet: Go answers the retry from the first try's session, sending nothing.
        assertNull(adder.add(IdentityInput.parse(link)))
        assertEquals(1, bridge.sent.size)
        assertSavedKeyIsPaired()
        close.countDown()
        first.join()
        assertEquals(listOf(new), config.accountNpubs)
        assertSavedKeyIsPaired()
    }

    @Test fun `a retry while the first login still runs uses the same key`() = runBlocking {
        val loggingIn = CountDownLatch(2)
        bridge.onBackground = { loggingIn.countDown(); loggingIn.await(10, TimeUnit.SECONDS) }
        val first = launch(Dispatchers.Default) { adder.add(IdentityInput.parse(link)) }
        while (bridge.sent.isEmpty()) Thread.sleep(5)
        first.cancel()
        assertNull(adder.add(IdentityInput.parse(link)))
        first.join()
        assertEquals(1, bridge.paired.toSet().size)
        assertSavedKeyIsPaired()
    }

    @Test fun `once a login is closed its key is forgotten`() {
        cancelDuringLogin()
        assertNull(add(link))
        assertEquals(2, bridge.paired.toSet().size)
        assertEquals(bridge.paired.last(), config.bunkerConfig(new)!!.clientSecretKey)
    }

    // ── A signer left behind by an older build's setup ───────────

    @Test fun `a signer no account here has is closed and can be added`() {
        val left = AccountBunkerConfig(storedLink, newHex, clientSecretKey = "old", clientPubkey = "old")
        store.update { it.copy(accountBunkerConfigs = mapOf(new to left)) }
        assertEquals(newHex, runBlocking { NIP46Service.connectForAccount(left, newHex) })
        assertNull(add(link))
        assertAdded("nip46")
        // Logged in afresh, not answered from the old session.
        assertEquals(listOf(link), bridge.sent)
        assertSavedKeyIsPaired()
        assertNull(bridge.active)
    }

    @Test fun `a leftover on a listed account's signer doesn't close that account's session`() {
        val ownerLink = "bunker://$ownerSigner?relay=wss://r.example"
        val mine = AccountBunkerConfig(ownerLink, ownerHex, clientSecretKey = "sk", clientPubkey = "pk")
        store.update { it.copy(accountBunkerConfigs = mapOf(owner to mine, new to mine.copy(signerPubkey = newHex))) }
        assertEquals(ownerHex, runBlocking { NIP46Service.connectForAccount(mine, ownerHex) })
        assertRefused(AccountAdder.SIGNER_IN_USE, ownerLink)
        assertEquals(ownerSigner, bridge.active)
    }

    // ── No key in logs ──────────────────────────────────────────

    @Test fun `no key, password or signer secret reaches the log`() {
        val lines = Collections.synchronizedList(mutableListOf<String>())
        mockkStatic(Log::class)
        try {
            every { Log.d(any(), any()) } answers { lines += secondArg<String>(); 0 }
            every { Log.i(any(), any()) } answers { lines += secondArg<String>(); 0 }
            every { Log.w(any(), any<String>()) } answers { lines += secondArg<String>(); 0 }
            every { Log.e(any(), any()) } answers { lines += secondArg<String>(); 0 }
            every { Log.e(any(), any(), any()) } answers { lines += "${secondArg<String>()} ${thirdArg<Throwable?>()}"; 0 }
            nsecStoreWorks = false
            add(newNsec)
            nsecStoreWorks = true
            add("ncryptsec1abc", "wrong")
            bridge.onBackground = { error("refused $link") }
            add(link)
            bridge.onBackground = {}
            add(link)
            add(newNsec)
            for (secret in listOf(newNsec, newKeyHex, "ncryptsec1abc", "secret=once", "f6".repeat(32))) {
                assertFalse(lines.any { secret in it })
            }
        } finally {
            unmockkStatic(Log::class)
        }
    }

    @Test fun `a look-only account's key is stored only once its removal is called off`() {
        assertNull(add(new))
        val held = mutableListOf<Boolean>()
        var works = false
        val careful = AccountAdder(store, credentials, { nameResult }, { added += it }) { held += new in credentialKeys; works }
        assertEquals(AccountAdder.KEY_NOT_SAVED, runBlocking { careful.add(IdentityInput.parse(newNsec)) })
        assertTrue(credentialKeys.isEmpty() && nsecs.isEmpty())
        works = true
        assertNull(runBlocking { careful.add(IdentityInput.parse(newNsec)) })
        assertEquals("asked before the key was there", listOf(false, false), held)
        assertEquals(mapOf(new to newKeyHex), credentialKeys)
    }
}
