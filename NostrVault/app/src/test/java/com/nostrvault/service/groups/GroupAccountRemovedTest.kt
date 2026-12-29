package com.nostrvault.service.groups

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.model.groups.GroupSend
import com.nostrvault.data.model.groups.GroupWireEvent
import com.nostrvault.relay.HavenBridge
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.unmockkObject
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/** Removing an account takes its unsent group messages off the phone, and a send still running can't put one back. */
@OptIn(ExperimentalCoroutinesApi::class)
class GroupAccountRemovedTest {
    private val me = "b".repeat(64)
    private val relayUrl = "wss://groups.example.com"
    private val ref = GroupRef(relayUrl, "studygroup1")
    private val scheduler = kotlinx.coroutines.test.TestCoroutineScheduler()
    private val dispatcher = StandardTestDispatcher(scheduler)
    private val account = MutableStateFlow(me)
    private val relays = HashMap<String, MutableList<FakeGroupRelay>>()
    private var list: List<GroupWireEvent>? = null
    private var nextId = 0
    private var signs = true
    private val relayKeyHex = "a".repeat(64)
    private var relayKey = kotlinx.coroutines.CompletableDeferred(relayKeyHex)
    private lateinit var g: GroupService

    private fun list10009(vararg groups: List<String>) = GroupWireEvent.of(
        "1".repeat(64), me, 100, 10009, groups.toList(), "",
    )

    private val prefs = FakePrefs()

    @Before fun setUp() { g = service() }

    private fun service(): GroupService {
        val config = mockk<ConfigStore>()
        every { config.activeAccountHexPubkey } returns account
        val g = GroupService(prefs, config, null, dispatcher, dispatcher) { false }
        g.connect = { url -> FakeGroupRelay(url).also { relays.getOrPut(url) { mutableListOf() } += it } }
        g.verify = { true }
        g.readList = { list }
        g.fetchRelayKey = { relayKey.await() }
        g.sending.canSignNow = { true }
        g.sending.signer = { kind, content, tags ->
            if (!signs) null else {
                val id = (++nextId).toString().padStart(64, '0')
                GroupSending.Signed(GroupWireEvent.of(id, account.value, 1000, kind, tags, content), "[\"EVENT\",{\"id\":\"$id\"}]")
            }
        }
        return g
    }

    private fun TestScope.startWithGroup() {
        list = listOf(list10009(listOf("group", "studygroup1", relayUrl, "Study")))
        g.start()
        runCurrent()
    }

    private fun remove() {
        val store = mockk<ConfigStore>(relaxed = true) {
            io.mockk.coEvery { save() } returns true
            every { config } returns MutableStateFlow(com.nostrvault.relay.HavenConfig(ownerNpub = "npub1owner"))
        }
        val messages = mockk<com.nostrvault.service.DMService>(relaxed = true) { every { configStore } returns store }
        val dir = java.nio.file.Files.createTempDirectory("group-removed").toFile()
        val remover = com.nostrvault.service.AccountRemover(
            mockk { every { filesDir } returns dir }, store, mockk(relaxed = true), g, { mockk(relaxed = true) }, { messages },
        ).also { it.disk = dispatcher }
        com.nostrvault.ui.screens.settings.AccountSettingsViewModel(
            store, mockk(relaxed = true), mockk(relaxed = true), remover,
        ).removeAccount("npub1me")
    }

    @Before fun mocks() {
        Dispatchers.setMain(UnconfinedTestDispatcher(scheduler))
        mockkObject(HavenBridge)
        every { HavenBridge.decodeNpub("npub1me") } returns me
    }

    @After fun off() { unmockkObject(HavenBridge); Dispatchers.resetMain() }

    @Test fun removingTheAccountRemovesItsUnsentMessages() = runTest(scheduler) {
        startWithGroup()
        launch { g.sending.send("private words", ref) }
        runCurrent()
        assertTrue(prefs.all.toString().contains("private words"))
        account.value = "c".repeat(64)
        runCurrent()
        remove()
        runCurrent()
        assertFalse("still on the phone", prefs.all.toString().contains("private words"))
    }

    /** The switch away hasn't arrived when the account goes: the send's own end must not save the message again. */
    @Test fun aSendStillRunningCannotSaveItAgain() = runTest(scheduler) {
        startWithGroup()
        launch { g.sending.send("private words", ref) }
        runCurrent()
        remove()
        runCurrent()
        assertFalse(prefs.all.toString().contains("private words"))
        account.value = "c".repeat(64)
        advanceTimeBy(GroupSend.DEADLINE_MS + 1_000)
        runCurrent()
        assertFalse("came back", prefs.all.toString().contains("private words"))
        assertTrue(g.outgoing.value.isEmpty())
    }

    /** ... nor one whose signer answers only after the account is gone. */
    @Test fun aSignerAnsweringLateCannotSaveItEither() = runTest(scheduler) {
        startWithGroup()
        val signer = CompletableDeferred<Unit>()
        val signed = g.sending.signer
        g.sending.signer = { kind, content, tags -> signer.await(); signed(kind, content, tags) }
        launch { g.sending.send("private words", ref) }
        runCurrent()
        remove()
        runCurrent()
        signer.complete(Unit)
        runCurrent()
        assertFalse(prefs.all.toString().contains("private words"))
    }

    /** Another account's unsent messages stay. */
    @Test fun removingAnotherAccountKeepsTheseMessages() = runTest(scheduler) {
        startWithGroup()
        launch { g.sending.send("private words", ref) }
        runCurrent()
        every { HavenBridge.decodeNpub("npub1me") } returns "d".repeat(64)
        remove()
        runCurrent()
        assertTrue(prefs.all.toString().contains("private words"))
        assertEquals(1, g.outgoing.value.size)
    }
}
