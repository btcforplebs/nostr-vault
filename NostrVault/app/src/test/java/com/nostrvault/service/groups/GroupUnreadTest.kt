package com.nostrvault.service.groups

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.groups.GroupList10009
import com.nostrvault.data.model.groups.GroupMessage
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.model.groups.GroupWireEvent
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * The Messages dot's group half and the group alerts' trigger (Logen 283d8461):
 * marks taken at app level, the chat on screen read as it arrives, and only
 * live messages from others announced.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class GroupUnreadTest {
    private val me = "b".repeat(64)
    private val them = "c".repeat(64)
    private val relayUrl = "wss://groups.example.com"
    private val ref = GroupRef(relayUrl, "studygroup1")
    private val scheduler = kotlinx.coroutines.test.TestCoroutineScheduler()
    private val dispatcher = StandardTestDispatcher(scheduler)
    private val account = MutableStateFlow(me)
    private val relays = HashMap<String, MutableList<FakeGroupRelay>>()
    private val stored = HashMap<String, Long>()
    private var nextId = 0
    private lateinit var g: GroupService
    private lateinit var unread: GroupUnread

    @Before fun setUp() {
        val config = mockk<ConfigStore>()
        every { config.activeAccountHexPubkey } returns account
        g = GroupService(FakePrefs(), config, null, dispatcher, dispatcher) { false }
        g.connect = { url -> FakeGroupRelay(url).also { relays.getOrPut(url) { mutableListOf() } += it } }
        g.verify = { true }
        g.readList = { listOf(GroupWireEvent.of("1".repeat(64), me, 100, 10009, listOf(listOf("group", "studygroup1", relayUrl, "Study")), "")) }
        g.fetchRelayKey = { "a".repeat(64) }
        unread = GroupUnread(
            g,
            { acct, refs -> refs.mapNotNull { r -> stored["$acct|${r.groupId}"]?.let { r to it } }.toMap() },
            { acct, marks -> marks.forEach { (r, at) -> stored["$acct|${r.groupId}"] = at } },
            dispatcher,
        )
    }

    private fun relay() = relays.getValue(relayUrl).last()
    private fun contentSub() = relay().sent.first { it.startsWith("[\"REQ\"") && it.contains("\"#h\"") }
        .substringAfter("[\"REQ\",\"").substringBefore('"')
    private fun chat(at: Long, from: String = them): String {
        val id = (++nextId).toString().padStart(64, '0')
        return """["EVENT","${contentSub()}",{"id":"$id","pubkey":"$from","created_at":$at,"kind":9,"tags":[["h","studygroup1"]],"content":"hi $at","sig":""}]"""
    }

    private fun TestScope.loadedWithHistory() {
        g.start(); runCurrent()
        relay().relay(chat(100))
        relay().relay("""["EOSE","${contentSub()}"]""")
        runCurrent()
    }

    @Test fun historyTakesAMarkAtAppLevelAndLightsNothing() = runTest(scheduler) {
        loadedWithHistory()
        assertEquals(100L, unread.marks.value[ref])
        assertEquals(100L, stored["$me|studygroup1"])
        assertFalse(unread.any.value)
    }

    @Test fun liveMessageFromSomeoneElseLightsTheDotAndIsAnArrival() = runTest(scheduler) {
        val arrivals = mutableListOf<GroupMessage>()
        backgroundScope.launch(dispatcher) { g.arrivals.collect { arrivals += it.second } }
        loadedWithHistory()
        relay().relay(chat(200))
        runCurrent()
        assertTrue(unread.any.value)
        assertEquals(setOf(ref), unread.unread.value)
        assertEquals(listOf(200L), arrivals.map { it.createdAt })
    }

    @Test fun ownMessagesAndHistoryAreNeverArrivals() = runTest(scheduler) {
        val arrivals = mutableListOf<GroupMessage>()
        backgroundScope.launch(dispatcher) { g.arrivals.collect { arrivals += it.second } }
        loadedWithHistory()
        relay().relay(chat(200, from = me))
        runCurrent()
        assertTrue(arrivals.isEmpty())
        assertFalse("your own message lights nothing", unread.any.value)
    }

    @Test fun markReadClearsTheDot() = runTest(scheduler) {
        loadedWithHistory()
        relay().relay(chat(200)); runCurrent()
        unread.markRead(ref); runCurrent()
        assertFalse(unread.any.value)
        assertEquals(200L, stored["$me|studygroup1"])
    }

    @Test fun theOpenChatReadsWhatArrivesAndClosingStopsThat() = runTest(scheduler) {
        loadedWithHistory()
        unread.opened(ref); runCurrent()
        relay().relay(chat(200)); runCurrent()
        assertFalse(unread.any.value)
        assertEquals(200L, unread.marks.value[ref])
        unread.closed(ref); runCurrent()
        relay().relay(chat(300)); runCurrent()
        assertTrue(unread.any.value)
    }

    @Test fun storedMarksComeBackSoAnOldUnreadStillShows() = runTest(scheduler) {
        stored["$me|studygroup1"] = 50L
        loadedWithHistory()
        assertEquals(50L, unread.marks.value[ref])
        assertTrue("a message after the stored mark is unread", unread.any.value)
    }

    @Test fun newMarksBaselinesAndReadsOnlyTheOpenJoinedGroup() {
        val other = GroupRef(relayUrl, "other")
        val entries = listOf(GroupList10009.Entry(ref, null))
        fun msg(at: Long) = GroupMessage("x$at", them, "", at, 9, false)
        val states = mapOf(
            ref to GroupService.GroupState(messages = listOf(msg(10), msg(20)), loaded = true),
            other to GroupService.GroupState(messages = listOf(msg(30)), loaded = true),
        )
        assertEquals(mapOf(ref to 20L), GroupUnread.newMarks(entries, states, emptyMap(), null))
        assertEquals(mapOf(ref to 20L), GroupUnread.newMarks(entries, states, mapOf(ref to 10L), ref))
        assertEquals(emptyMap<GroupRef, Long>(), GroupUnread.newMarks(entries, states, mapOf(ref to 10L), null))
        assertEquals("a group not joined is never marked", emptyMap<GroupRef, Long>(), GroupUnread.newMarks(entries, states, mapOf(ref to 20L), other))
    }
}
