package com.nostrvault.service.groups

import android.content.Context
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.PostingAccount
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.model.groups.GroupSend
import com.nostrvault.data.model.groups.GroupWireEvent
import com.nostrvault.service.NostrService
import com.nostrvault.service.isReadOnlyAccount
import com.nostrvault.ui.notification.NotificationManager
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.mockkStatic
import io.mockk.unmockkObject
import io.mockk.unmockkStatic
import io.mockk.verify
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestCoroutineScheduler
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/** Leaving, deleting or being taken out of a group ends its voice room (here: one still being joined; no LiveKit). */
@OptIn(ExperimentalCoroutinesApi::class)
class GroupVoiceEndsTest {
    private val me = "b".repeat(64)
    private val relayKey = "a".repeat(64)
    private val url = "wss://groups.example.com"
    private val ref = GroupRef(url, "study")
    private val scheduler = TestCoroutineScheduler()
    private val dispatcher = StandardTestDispatcher(scheduler)
    private lateinit var relay: FakeGroupRelay
    private lateinit var g: GroupService
    private lateinit var voice: GroupVoiceService
    private val notifications = mockk<NotificationManager>(relaxed = true)
    private var next = 0

    @Before fun setUp() {
        Dispatchers.setMain(dispatcher)
        mockkObject(GroupVoiceForegroundService)
        every { GroupVoiceForegroundService.stop(any()) } returns Unit
        val config = mockk<ConfigStore> { every { activeAccountHexPubkey } returns MutableStateFlow(me) }
        g = GroupService(FakePrefs(), config, null, dispatcher, dispatcher) { false }
        g.connect = { FakeGroupRelay(it).also { r -> relay = r } }
        g.verify = { true }
        g.readList = { listOf(GroupWireEvent.of("1".repeat(64), me, 100, 10009, listOf(listOf("group", "study", url, "Study")), "")) }
        g.fetchRelayKey = { relayKey }
        g.sending.canSignNow = { true }
        g.sending.signer = { kind, content, tags ->
            val id = "${++next}".padStart(64, '0')
            GroupSending.Signed(GroupWireEvent.of(id, me, 1000, kind, tags, content), "[\"EVENT\",{\"id\":\"$id\"}]")
        }
        // The voice pass never arrives: the room stays Joining.
        mockkStatic("com.nostrvault.service.NostrServiceSigningKt")
        val nostr = mockk<NostrService>(relaxed = true) {
            every { isReadOnlyAccount() } returns false
            every { lockPostingAccount() } returns PostingAccount.Lock("npub1me", me)
            coEvery { signEventAsync(any(), any(), any(), any(), any(), any(), any(), any()) } coAnswers { CompletableDeferred<Nothing>().await() }
        }
        voice = GroupVoiceService(mockk<Context>(relaxed = true), config, g, nostr, notifications)
    }

    @After fun tearDown() { unmockkObject(GroupVoiceForegroundService); unmockkStatic("com.nostrvault.service.NostrServiceSigningKt"); Dispatchers.resetMain() }

    private fun sub(marker: String) = relay.sent.first { it.startsWith("[\"REQ\"") && it.contains(marker) }.substringAfter("[\"REQ\",\"").substringBefore('"')

    private fun TestScope.event(marker: String, id: Int, kind: Int, tags: String, by: String = relayKey, at: Int = 1) {
        relay.relay("""["EVENT","${sub(marker)}",{"id":"${"$id".padStart(64, '9')}","pubkey":"$by","created_at":$at,"kind":$kind,"tags":$tags,"content":"","sig":""}]""")
        runCurrent()
    }

    private fun TestScope.inRoom() { g.start(); runCurrent(); voice.join(ref); runCurrent(); assertTrue("${voice.state.value}", voice.state.value is GroupVoiceService.State.Joining) }
    private fun TestScope.loaded() { relay.relay("""["EOSE","${sub("\"kinds\":[9]")}"]"""); runCurrent() }
    private fun ended() = voice.state.value is GroupVoiceService.State.Idle
    private val chat = "\"kinds\":[9]"
    private val takenOut get() = """[["h","study"],["p","$me"]]"""

    @Test fun `leaving the group ends its room, with no notice`() = runTest(scheduler) {
        inRoom()
        val leaving = async { g.sending.leave(ref) }
        runCurrent()
        relay.relay("""["OK","${"1".padStart(64, '0')}",true,""]""")
        runCurrent()
        assertEquals(GroupSend.State.Sent, leaving.await())
        assertTrue(ended())
        verify(exactly = 0) { notifications.showError(any(), any(), any(), any()) }
    }

    @Test fun `deleting the group ends its room`() = runTest(scheduler) {
        inRoom()
        val deleting = async { g.admin.deleteGroup(ref) }
        runCurrent()
        relay.relay("""["OK","${"1".padStart(64, '0')}",true,""]""")
        runCurrent()
        assertEquals(null, deleting.await())
        assertTrue(ended())
    }

    @Test fun `being removed ends the room and says so`() = runTest(scheduler) {
        inRoom(); loaded()
        event(chat, 1, 9001, takenOut)
        assertTrue(ended())
        verify(exactly = 1) { notifications.showError(GroupVoiceService.REMOVED, any(), any(), any()) }
    }

    @Test fun `someone else deleting the group ends it too`() = runTest(scheduler) {
        inRoom(); loaded()
        event(chat, 1, 9008, """[["h","study"]]""")
        assertTrue(ended())
    }

    @Test fun `a member list without you ends it, if you were on the one before`() = runTest(scheduler) {
        inRoom()
        event("39002", 1, 39002, """[["d","study"],["p","${"c".repeat(64)}"]]""", at = 1)
        assertTrue("never named: says nothing", !ended())
        event("39002", 2, 39002, """[["d","study"],["p","$me"]]""", at = 2)
        assertTrue(!ended())
        event("39002", 3, 39002, """[["d","study"],["p","${"c".repeat(64)}"]]""", at = 3)
        assertTrue(ended())
    }

    @Test fun `an old removal, a stranger's, or another person's changes nothing`() = runTest(scheduler) {
        inRoom()
        event(chat, 1, 9001, takenOut)
        loaded()
        event(chat, 1, 9001, takenOut)
        event(chat, 2, 9001, takenOut, by = "d".repeat(64))
        event(chat, 3, 9001, """[["h","study"],["p","${"c".repeat(64)}"]]""")
        assertTrue(!ended())
    }
}
