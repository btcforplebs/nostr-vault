package com.nostrvault.service

import kotlinx.coroutines.yield
import kotlinx.coroutines.launch
import androidx.lifecycle.ViewModelStore
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.BlockedPeople
import com.nostrvault.data.model.PostingAccount
import com.nostrvault.data.model.UnpublishedBlocks
import com.nostrvault.relay.HavenConfig
import com.nostrvault.ui.notification.NotificationManager
import com.nostrvault.ui.screens.settings.BlockedSettingsViewModel
import io.mockk.coEvery
import io.mockk.coVerify
import io.mockk.every
import io.mockk.mockk
import io.mockk.verify
import java.security.SecureRandom
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import kotlinx.serialization.decodeFromString
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * A block that never reached a relay was undone at the next launch, when the older published mute list replaced this
 * device's (Android hunt 2026-12-22, bug 11). It stays blocked, goes out with the next block, and the person is told.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class UnpublishedBlockTest {
    private fun throwaway(): String = ByteArray(32).also { SecureRandom().nextBytes(it) }.joinToString("") { "%02x".format(it) }

    private val alice = throwaway()
    private val npubs = mapOf("npub1alice" to alice, "npub1carol" to throwaway(), "npub1dave" to throwaway(), "npub1erin" to throwaway())
    private fun hex(npub: String) = npubs.getValue(npub)
    private val own = listOf("wss://own.example")
    private val config = MutableStateFlow(HavenConfig(ownerNpub = "npub1alice"))
    private val store = mockk<ConfigStore>(relaxed = true)
    private val nostr = mockk<NostrService>(relaxed = true)
    /** The published list on the relays, and how many of the two asked answer. */
    private var published = list(100, "npub1carol")
    private var answered = 2
    /** What the relays say to the list sent; null while none has answered. */
    private var outcome: BroadcastTally.Outcome? = BroadcastTally.Outcome.ACCEPTED
    private val sent = mutableListOf<NostrEvent>()

    private fun list(at: Long, vararg blocked: String) =
        NostrEvent("e".repeat(60) + at, alice, at, 10000, blocked.map { listOf("p", hex(it)) }, "", "")

    @Before fun setUp() {
        Dispatchers.setMain(UnconfinedTestDispatcher())
        every { store.config } returns config
        every { store.update(any()) } answers { config.value = firstArg<(HavenConfig) -> HavenConfig>()(config.value) }
        // As ConfigStore.blockProfile and unblockProfile.
        every { store.blockProfile(any()) } answers { callOriginal() }
        every { store.unblockProfile(any()) } answers { callOriginal() }
        every { nostr.configStore } returns store
        every { nostr.ownerHexPubkey } returns alice
        every { nostr.activeHexPubkey } returns alice
        every { nostr.lockPostingAccount() } returns PostingAccount.Lock(npub = "npub1alice", hex = alice)
        every { nostr.npubToHex(any()) } answers { npubs[firstArg()] }
        every { nostr.hexToNpub(any()) } answers { npubs.entries.firstOrNull { it.value == firstArg<String>() }?.key }
        every { nostr.relayLists } returns MutableStateFlow(emptyMap())
        every { nostr.replaceableNewest } returns ReplaceableLedger { emptyMap() }
        coEvery { nostr.ownListRelays(alice) } returns own
        coEvery { nostr.lookupNewestReplaceable(10000, alice, any(), any(), any()) } answers {
            if (answered == 0) NostrService.ReplaceableLookup(null, asked = 2, answered = 0)
            else NostrService.ReplaceableLookup(published, asked = 2, answered = 2, answeredBy = own.toSet() + "wss://purplepag.es", from = own.toSet())
        }
        coEvery { nostr.signEventAsync(10000, any(), any(), any(), any(), any(), any(), any()) } answers {
            NostrEvent("1".repeat(63) + sent.size, alice, 200L + sent.size, 10000, arg(2), arg(1), "")
        }
        every { nostr.postEvent(any(), any()) } answers {
            sent += firstArg<NostrEvent>()
            outcome?.let { secondArg<((BroadcastTally.Outcome) -> Unit)?>()?.invoke(it) }
        }
    }

    @After fun tearDown() = Dispatchers.resetMain()

    private val told = mutableListOf<String>()

    private fun block(npub: String): String? = runBlocking {
        store.blockProfile(npub)
        nostr.publishMuteListChangeImpl(
            "npub1alice", add = listOf(npub), remove = emptyList(),
            localBlocks = config.value.blockedForActiveAccount(), onRefused = { told += it },
        )
    }

    /** The next launch: a new ledger, and the published list read again. */
    private fun relaunch() = runBlocking {
        config.value = Json.decodeFromString<HavenConfig>(Json.encodeToString(config.value))
        every { nostr.replaceableNewest } returns ReplaceableLedger { emptyMap() }
        nostr.applyMuteList(alice, published.id, published.tags, published.content, published.createdAt)
    }

    private fun blocked() = config.value.blockedForActiveAccount().toSet()

    @Test fun `a block that couldn't be published stays after a relaunch`() {
        answered = 0
        assertTrue(block("npub1dave")!!.contains("saved on this device only"))
        relaunch()
        assertEquals(setOf("npub1carol", "npub1dave"), blocked())
    }

    @Test fun `a block every relay refuses is said and stays after a relaunch`() {
        outcome = BroadcastTally.Outcome.REFUSED
        assertNull(block("npub1dave"))
        assertEquals(listOf("Block saved on this device only: no relay accepted it. Try again later."), told)
        relaunch()
        assertEquals(setOf("npub1carol", "npub1dave"), blocked())
    }

    @Test fun `the app closing before any relay answers keeps the block`() {
        outcome = null
        block("npub1dave")
        relaunch()
        assertEquals(setOf("npub1carol", "npub1dave"), blocked())
    }

    @Test fun `the next block publishes the one that waited`() {
        answered = 0
        block("npub1dave")
        answered = 2
        block("npub1erin")
        assertEquals(setOf("npub1carol", "npub1dave", "npub1erin").map(::hex).toSet(), sent.last().tags.map { it[1] }.toSet())
        assertEquals(emptyMap<String, List<String>>(), config.value.unpublishedBlocksPerAccount)
    }

    @Test fun `once a relay has it, another app's unblock counts`() {
        block("npub1dave")
        assertEquals(emptyMap<String, List<String>>(), config.value.unpublishedBlocksPerAccount)
        published = list(300, "npub1carol")
        relaunch()
        assertEquals(setOf("npub1carol"), blocked())
    }

    @Test fun `an unblock forgets the waiting block`() {
        answered = 0
        block("npub1dave")
        config.value = BlockedPeople.unblock(config.value, "npub1dave")
        relaunch()
        assertEquals(setOf("npub1carol"), blocked())
    }

    @Test fun `a waiting block that is private on the list never turns public`() {
        config.value = config.value.copy(
            unpublishedBlocksPerAccount = mapOf("npub1alice" to listOf("npub1dave")),
            privateBlockedNpubsPerAccount = mapOf("npub1alice" to listOf("npub1dave")),
        )
        block("npub1erin")
        assertEquals(setOf("npub1carol", "npub1erin").map(::hex).toSet(), sent.last().tags.map { it[1] }.toSet())
        val waiting = HavenConfig(unpublishedBlocksPerAccount = mapOf("npub1alice" to listOf("npub1dave")))
        assertEquals(listOf("npub1erin"), UnpublishedBlocks.keptOver(waiting, "npub1alice", listOf("npub1erin"), private = listOf("npub1dave")))
    }

    @Test fun `leaving Blocked mid-publish doesn't cancel the block`() {
        val lookup = CompletableDeferred<String?>()
        val notifications = mockk<NotificationManager>(relaxed = true)
        coEvery { nostr.publishMuteListChange(any(), any(), any(), any(), any(), any(), any()) } coAnswers { lookup.await() }
        val vm = BlockedSettingsViewModel(store, nostr, notifications)
        val page = ViewModelStore().apply { put("blocked", vm) }
        vm.block("npub1dave")
        page.clear()
        lookup.complete("Block saved on this device only: test")
        coVerify(exactly = 1) { nostr.publishMuteListChange(any(), any(), any(), any(), any(), any(), any()) }
        verify(timeout = 2_000, exactly = 1) { notifications.showError("Block saved on this device only: test", any(), any()) }
    }

    /** The list on the relays, read as at launch or on a return to the app. */
    private fun readFromRelays(list: NostrEvent) = runBlocking { published = list; nostr.syncMuteList(alice) }

    @Test fun `a block a relay has without saying so stops waiting, and another app's unblock stays`() {
        outcome = null
        block("npub1dave")
        readFromRelays(list(300, "npub1carol", "npub1dave"))
        assertEquals(emptyMap<String, List<String>>(), config.value.unpublishedBlocksPerAccount)
        readFromRelays(list(400, "npub1carol"))
        assertEquals(setOf("npub1carol"), blocked())
        outcome = BroadcastTally.Outcome.ACCEPTED
        block("npub1erin")
        assertEquals(setOf("npub1carol", "npub1erin").map(::hex).toSet(), sent.last().tags.map { it[1] }.toSet())
    }

    @Test fun `an older list from a relay doesn't end the wait`() {
        outcome = BroadcastTally.Outcome.REFUSED
        block("npub1dave")
        readFromRelays(list(100, "npub1carol", "npub1dave"))
        assertEquals(listOf("npub1dave"), config.value.unpublishedBlocksPerAccount["npub1alice"])
    }

    private fun unblockDuringLookup(answer: NostrService.ReplaceableLookup) = runBlocking {
        answered = 0
        block("npub1dave")
        val gate = CompletableDeferred<Unit>()
        coEvery { nostr.lookupNewestReplaceable(10000, alice, any(), any(), any()) } coAnswers { gate.await(); answer }
        store.blockProfile("npub1erin")
        val next = launch {
            nostr.publishMuteListChangeImpl("npub1alice", add = listOf("npub1erin"), remove = emptyList(),
                localBlocks = config.value.blockedForActiveAccount())
        }
        yield()
        store.unblockProfile("npub1dave")
        gate.complete(Unit)
        next.join()
    }

    private val everyone = own.toSet() + "wss://purplepag.es"

    @Test fun `someone unblocked while the next block looks the list up isn't published`() {
        unblockDuringLookup(NostrService.ReplaceableLookup(published, asked = 2, answered = 2, answeredBy = everyone, from = own.toSet()))
        assertEquals(setOf("npub1carol", "npub1erin").map(::hex).toSet(), sent.last().tags.map { it[1] }.toSet())
        assertEquals(setOf("npub1carol", "npub1erin"), blocked())
    }

    @Test fun `nor when the account has no list yet`() {
        unblockDuringLookup(NostrService.ReplaceableLookup(null, asked = 2, answered = 2, answeredBy = everyone))
        assertEquals(setOf(hex("npub1erin")), sent.last().tags.map { it[1] }.toSet())
    }

    @Test fun `a refused private block never goes out in public later`() {
        config.value = config.value.copy(signingMode = "amber")
        val amber = mockk<AmberSignerService>(relaxed = true)
        every { nostr.amberSignerService } returns amber
        coEvery { amber.nip44Encrypt(any(), any()) } answers { firstArg() }
        coEvery { amber.nip44Decrypt(any(), any(), any()) } answers { firstArg() }
        answered = 0
        block("npub1dave")
        answered = 2
        outcome = BroadcastTally.Outcome.REFUSED
        runBlocking {
            nostr.publishMuteListChangeImpl("npub1alice", add = listOf("npub1dave"), remove = emptyList(), localBlocks = emptyList(), privately = true, onRefused = { told += it })
        }
        assertEquals("Private block not saved: no relay accepted it. Try again later. They'll be unblocked when the app next opens.", told.last())
        relaunch()
        assertEquals(setOf("npub1carol"), blocked())
        outcome = BroadcastTally.Outcome.ACCEPTED
        block("npub1erin")
        assertEquals(setOf("npub1carol", "npub1erin").map(::hex).toSet(), sent.last().tags.map { it[1] }.toSet())
    }
}
