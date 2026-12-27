package com.nostrvault.service

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.local.CredentialStore
import com.nostrvault.data.model.MessageReaction
import com.nostrvault.relay.HavenBridge
import com.nostrvault.relay.HavenConfig
import com.nostrvault.relay.VerifiedEvents
import com.nostrvault.ui.screens.settings.AccountSettingsViewModel
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.unmockkAll
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.concurrent.CountDownLatch

/** Removing an account takes its messages off the phone. No other account's, and never on a guess. */
@OptIn(ExperimentalCoroutinesApi::class)
class DMAccountRemovedTest {
    // Other keys in each run: which accounts were removed is remembered for the whole process.
    private fun key() = List(64) { "0123456789abcdef".random() }.joinToString("")
    private val owner = key()
    private val second = key()
    private val gone = key()
    private val bob = "d".repeat(64)
    private val now = System.currentTimeMillis() / 1000
    private val main = java.util.concurrent.Executors.newSingleThreadExecutor().asCoroutineDispatcher()
    private val active = MutableStateFlow(owner)
    private val loaded = MutableStateFlow(true)
    private lateinit var dir: File
    private lateinit var config: MutableStateFlow<HavenConfig>
    private lateinit var configStore: ConfigStore
    private lateinit var service: DMService

    private fun npub(hex: String) = HavenBridge.encodeNpub(hex)!!

    @Before
    fun setUp() {
        Dispatchers.setMain(main)
        dir = Files.createTempDirectory("dm-removed").toFile()
        mockkObject(CredentialStore, VerifiedEvents, NIP17Service)
        every { CredentialStore.getKeychainPassword(any()) } returns null
        every { CredentialStore.getNsec(any()) } returns null
        every { CredentialStore.getCredentialHexKey(any()) } returns "c".repeat(64)
        every { CredentialStore.deleteNsec(any()) } returns true
        every { CredentialStore.deleteKeychainPassword(any()) } returns true
        every { CredentialStore.deleteCredentialHexKey(any()) } returns true
        every { VerifiedEvents.verify(any<JsonObject>(), any()) } returns true
        config = MutableStateFlow(
            HavenConfig(
                ownerNpub = npub(owner), ownerHexKey = "c".repeat(64), relayPort = 1, accountNpubs = listOf(npub(second)),
                appSupportDir = dir.absolutePath, dmRelays = emptyList(),
            ),
        )
        configStore = mockk(relaxed = true)
        coEvery { configStore.save() } returns true
        every { configStore.config } returns config
        every { configStore.loaded } returns loaded
        every { configStore.accountSwitches } returns active.drop(1)
        every { configStore.activeAccountHexPubkey } returns active
        coEvery { configStore.removeAccount(any()) } answers {
            val npub = firstArg<String>()
            if (active.value == HavenBridge.decodeNpub(npub)) active.value = owner
            config.value = config.value.copy(accountNpubs = config.value.accountNpubs - npub, activeAccountNpub = null)
        }
        service = newService()
    }

    private fun newService(): DMService {
        val nostr = mockk<NostrService>(relaxed = true)
        every { nostr.configStore } returns configStore
        every { nostr.activeHexPubkey } answers { active.value }
        every { nostr.relayLists } returns MutableStateFlow(emptyMap())
        every { nostr.dmRelayLists } returns MutableStateFlow(emptyMap())
        return DMService(configStore, CredentialStore, nostr, mockk(relaxed = true), stubFeedService())
    }

    @After
    fun tearDown() {
        service.scope.cancel()
        unmockkAll()
        Dispatchers.resetMain()
        main.close()
        dir.deleteRecursively()
    }

    private val kinds = listOf("cache", "pending", "reactions", "reads")
    private fun fill(hex: String) = kinds.forEach { File(dir, "dm_${it}_$hex.json").writeText(if (it == "reactions") "{}" else if (it == "reads") """{"began":1}""" else "[]") }
    private fun filesOf(hex: String) = dir.list()!!.filter { hex in it }.sorted()
    private fun addBack(hex: String) { config.value = config.value.copy(accountNpubs = (config.value.accountNpubs + npub(hex)).distinct()) }

    private suspend fun start() { withContext(main) { service.startListening() }; settled() }
    private suspend fun settled() { withContext(main) { }; if (service.hasStarted) service.readMarks.await(); service.switchSaveJob?.join() }
    /** As a tap on "Remove Account". */
    private suspend fun remove(hex: String) {
        val remover = AccountRemover(mockk { every { filesDir } returns dir }, configStore, CredentialStore, mockk(relaxed = true), { mockk(relaxed = true) }, { service })
        AccountSettingsViewModel(configStore, CredentialStore, mockk(relaxed = true), remover)
            .removeAccount(npub(hex)).join()
        settled()
    }

    private fun message(id: String) = DMMessage(id = id, content = "text $id", timestamp = now, senderPubkey = bob, isFromMe = false, isNIP04 = true)

    @Test
    fun `removing an account deletes all its message files, and nobody else's`() = runBlocking {
        addBack(gone)
        listOf(owner, second, gone).forEach(::fill)
        File(dir, "dm_cache_$gone.json.tmp").writeText("half")
        File(dir, "dm_cache_$gone.json.unreadable-17").writeText("set aside")
        val others = listOf("nostrvault_config.json", "drafts.json", "dm_other_$gone.json").onEach { File(dir, it).writeText("x") }
        remove(gone)
        assertEquals(listOf("dm_other_$gone.json"), filesOf(gone))
        assertEquals("the others keep theirs", listOf(4, 4), listOf(filesOf(owner).size, filesOf(second).size))
        assertTrue(others.all { File(dir, it).exists() })
    }

    @Test
    fun `removing the account in use leaves nothing, with a save, a reaction and a message on their way`() = runBlocking {
        addBack(gone)
        active.value = gone
        start()
        service.writeCache(owner, listOf(DMConversation(id = bob, messages = listOf(message("mine")))))
        val begun = CountDownLatch(1); val end = CountDownLatch(1)
        every { NIP17Service.unwrapGiftWrappedDM(any(), any(), any()) } answers {
            begun.countDown(); end.await()
            """{"pubkey":"$bob","kind":14,"created_at":$now,"content":"hi","tags":[["p","$gone"]]}"""
        }
        val generation = service.switchGeneration
        val marks = service.readMarks.await()
        withContext(main) { service.addMessageToConversation(bob, message("one")) }
        val opening = service.scope.launch(Dispatchers.IO) {
            val content = java.util.Base64.getEncoder().encodeToString(ByteArray(120) { if (it == 0) 2 else 7 })
            service.handleIncomingGiftWrap(
                Json.parseToJsonElement("""{"id":"${"1".repeat(64)}","pubkey":"${"9".repeat(64)}","kind":1059,"created_at":$now,"content":"$content","tags":[["p","$gone"]],"sig":"f"}""").jsonObject,
                generation,
            )
        }
        withContext(Dispatchers.IO) { begun.await() }
        withContext(main) { service.reactions.add(bob, MessageReaction("2".repeat(64), "3".repeat(64), bob, "+", null, now)) }
        service.saveCachedConversations()
        service.savePendingQueue()
        remove(gone)
        end.countDown()
        opening.join()
        // Everything that could still write, after the delete.
        marks.readUpTo("wss://relay.invalid", now)
        service.writeCache(gone, listOf(DMConversation(id = bob, messages = listOf(message("one")))))
        service.writePendingQueue(gone, listOf(Json.parseToJsonElement("""{"id":"x"}""").jsonObject))
        service.takeBackOptimisticSend(gone, bob, "one")
        delay(DMService.CACHE_SAVE_DEBOUNCE_MS + 500)
        assertEquals(emptyList<String>(), filesOf(gone))
        assertEquals("the owner's inbox is the one shown", listOf("mine"), service._conversations.value.flatMap { it.messages }.map { it.id })
    }

    @Test
    fun `a delete in the middle of saves leaves nothing behind`() = runBlocking {
        repeat(20) {
            val hex = key()
            addBack(hex)
            val saves = List(3) { launch(Dispatchers.IO) { repeat(200) { n -> DMFiles.write(File(dir, "dm_${kinds[it]}_$hex.json"), "[$n]") } } }
            service.forgetAccountAfterRemoving(hex)
            saves.forEach { it.join() }
            assertEquals(emptyList<String>(), filesOf(hex))
        }
    }

    private suspend fun DMService.forgetAccountAfterRemoving(hex: String) {
        configStore.removeAccount(npub(hex))
        forgetAccount(hex)!!.join()
    }

    @Test
    fun `an account added back keeps what comes then, and gets nothing of before`() = runBlocking {
        addBack(gone)
        fill(gone)
        service.writeCache(gone, listOf(DMConversation(id = bob, messages = listOf(message("old")))))
        start()
        remove(gone)
        addBack(gone)
        active.value = gone
        settled()
        assertEquals(0, service._conversations.value.size)
        withContext(main) { service.addMessageToConversation(bob, message("new")) }
        assertTrue(service.writeCacheNow())
        assertTrue("dm_cache_$gone.json" in filesOf(gone))
    }

    @Test
    fun `the owner under another name keeps everything`() = runBlocking {
        config.value = config.value.copy(ownerNpub = owner)
        fill(owner)
        assertEquals(null, service.forgetAccount(owner))
        assertEquals(4, filesOf(owner).size)
    }

    @Test
    fun `files left by accounts removed earlier go at the next start`() = runBlocking {
        listOf(owner, second, gone).forEach(::fill)
        // Written by a relay that was still running when the account went.
        val trust = File(dir, "relay_data").apply { mkdirs() }
        listOf(owner, second, gone).forEach { File(trust, "wot_cache_$it.json").writeText("{}") }
        start()
        for (i in 1..200) if (filesOf(gone).isNotEmpty()) delay(10)
        assertEquals(listOf(4, 0), listOf(filesOf(second).size, filesOf(gone).size))
        assertTrue(filesOf(owner).isNotEmpty())
        assertEquals(setOf("wot_cache_$owner.json", "wot_cache_$second.json"), trust.list()!!.toSet())
    }

    private fun sweepKeeps(why: String, change: () -> Unit) {
        listOf(second, gone).forEach(::fill)
        val before = config.value
        change()
        service.sweepRemovedAccounts()
        assertEquals(why, listOf(4, 4), listOf(filesOf(second).size, filesOf(gone).size))
        config.value = before
        loaded.value = true
        every { CredentialStore.getNsec(any()) } returns null
    }

    @Test
    fun `when the account list isn't sure, nothing is deleted`() {
        sweepKeeps("still loading") { loaded.value = false }
        sweepKeeps("empty") { config.value = HavenConfig(appSupportDir = dir.absolutePath) }
        sweepKeeps("no owner") { config.value = config.value.copy(ownerNpub = "") }
        val unreadable = MutableStateFlow(true)
        sweepKeeps("the key store doesn't open") { every { CredentialStore.unreadable } returns unreadable }
        unreadable.value = false
        sweepKeeps("an account that can't be read") { config.value = config.value.copy(accountNpubs = listOf(npub(second), "npub1broken")) }
        sweepKeeps("signed out, its signer still saved") { config.value = config.value.copy(accountSigningModes = mapOf(npub(gone) to "nip46")) }
        sweepKeeps("its key is still here") { every { CredentialStore.getNsec(gone) } returns "c".repeat(64) }
        sweepKeeps("the keys can't be read") { every { CredentialStore.getNsec(any()) } throws IllegalStateException("locked") }
        val aside = File(dir, "nostrvault_config.json.unreadable-1").apply { writeText("{") }
        sweepKeeps("an unreadable list was set aside") { }
        aside.delete()
        service.sweepRemovedAccounts()
        assertEquals("and then only the removed one's", listOf(4, 0), listOf(filesOf(second).size, filesOf(gone).size))
    }
}
