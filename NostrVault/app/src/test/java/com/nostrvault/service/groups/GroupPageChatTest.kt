package com.nostrvault.service.groups

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.groups.GroupMessage
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.model.groups.GroupWireEvent
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestCoroutineScheduler
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/** The chat of a group you haven't joined: read only while its page is open, and only when it's public. */
@OptIn(ExperimentalCoroutinesApi::class)
class GroupPageChatTest {
    private val me = "b".repeat(64)
    private val relayUrl = "wss://groups.example.com"
    private val ref = GroupRef(relayUrl, "walkers")
    private val scheduler = TestCoroutineScheduler()
    private val dispatcher = StandardTestDispatcher(scheduler)
    private val relays = mutableListOf<FakeGroupRelay>()
    private var list: List<GroupWireEvent> = emptyList()
    private lateinit var g: GroupService

    @Before fun setUp() {
        val config = mockk<ConfigStore>()
        every { config.activeAccountHexPubkey } returns MutableStateFlow(me)
        g = GroupService(FakePrefs(), config, null, dispatcher, dispatcher) { false }
        g.connect = { url -> FakeGroupRelay(url).also { relays += it } }
        g.verify = { true }
        g.readList = { list }
        g.fetchRelayKey = { "a".repeat(64) }
    }

    private fun relay() = relays.last()
    private fun chatReqs() = relay().sent.filter { it.startsWith("[\"REQ\"") && it.contains("\"#h\"") && it.contains("\"kinds\":[9]") }
    private fun sub(req: String) = req.substringAfter("[\"REQ\",\"").substringBefore('"')
    private fun event(sub: String, n: Int, kind: Int, tags: String, at: Int = 1) = relay().relay(
        """["EVENT","$sub",{"id":"${n.toString().padStart(64, '0')}","pubkey":"${"a".repeat(64)}","created_at":$at,"kind":$kind,"tags":$tags,"content":"hi","sig":""}]""",
    )
    private fun details(vararg flags: String, n: Int = 1) = event(
        sub(relay().sent.first { it.startsWith("[\"REQ\"") && it.contains("39000") }), n, 39000,
        """[["d","walkers"],["name","Walkers"]${flags.joinToString("") { ",[\"$it\"]" }}]""", at = n,
    )
    private fun TestScope.open(): () -> Unit {
        g.start(); runCurrent()
        return g.preview(ref).also { runCurrent() }
    }

    @Test fun aPublicGroupsChatIsReadWhileItsPageIsOpenThenForgotten() = runTest(scheduler) {
        val arrivals = mutableListOf<Pair<GroupRef, GroupMessage>>()
        val watcher = launch(UnconfinedTestDispatcher(scheduler)) { g.arrivals.collect { arrivals += it } }
        val release = open()
        assertTrue("not before its details say it's public", chatReqs().isEmpty())
        details(); runCurrent()
        val chat = sub(chatReqs().single())
        event(chat, 10, 9, """[["h","walkers"]]""")
        relay().relay("""["EOSE","$chat"]""")
        event(chat, 11, 9, """[["h","walkers"]]""", at = 2)
        runCurrent()
        assertEquals(2, g.states.value[ref]?.messages?.size)
        assertTrue("no alerts from a group you're not in", arrivals.isEmpty())
        assertFalse("never signed in to", GroupRelayKeys.current(me).contains(relayUrl))
        assertTrue("nothing published", relay().sent.none { it.startsWith("[\"EVENT\"") })
        release(); runCurrent()
        assertTrue(relay().sent.contains("[\"CLOSE\",\"$chat\"]"))
        assertTrue(g.states.value[ref]?.messages.orEmpty().isEmpty())
        watcher.cancel()
    }

    @Test fun aPrivateGroupsChatIsNeverReadAndStopsIfItTurnsPrivate() = runTest(scheduler) {
        val release = open()
        details("private"); runCurrent()
        assertTrue(chatReqs().isEmpty())
        details(n = 2); runCurrent()
        val chat = sub(chatReqs().single())
        event(chat, 10, 9, """[["h","walkers"]]"""); runCurrent()
        details("private", n = 3); runCurrent()
        assertTrue(relay().sent.contains("[\"CLOSE\",\"$chat\"]"))
        assertTrue(g.states.value[ref]?.messages.orEmpty().isEmpty())
        release()
    }

    @Test fun aRelayThatKeepsItsChatForMembersIsAChatProblemOnly() = runTest(scheduler) {
        val release = open()
        details(); runCurrent()
        relay().relay("""["CLOSED","${sub(chatReqs().single())}","restricted: members only"]"""); runCurrent()
        assertEquals(true, g.states.value[ref]?.chatProblem)
        assertEquals("Walkers", g.states.value[ref]?.info?.name)
        release(); runCurrent()
        assertNull(g.states.value[ref]?.problem)
    }

    @Test fun closingThePageOfAGroupYouAreInKeepsItsChat() = runTest(scheduler) {
        list = listOf(GroupWireEvent.of("1".repeat(64), me, 100, 10009, listOf(listOf("group", "walkers", relayUrl, "Walkers")), ""))
        val release = open()
        details(); runCurrent()
        val chat = sub(chatReqs().single())
        event(chat, 10, 9, """[["h","walkers"]]"""); runCurrent()
        release(); runCurrent()
        assertFalse(relay().sent.contains("[\"CLOSE\",\"$chat\"]"))
        assertEquals(1, g.states.value[ref]?.messages?.size)
    }
}
