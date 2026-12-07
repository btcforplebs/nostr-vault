package com.nostrvault.service.groups

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.model.groups.GroupWireEvent
import com.nostrvault.service.groups.GroupMuteSetting.Mode
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestCoroutineScheduler
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * Per-group mute (RESEARCH/NV_GROUP_MUTE_CHECK_2026_12_07 §3): the pure rule,
 * the per-account store, and a muted group kept out of the Messages dot while
 * its row stays unread.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class GroupMuteTest {
    private val me = "b".repeat(64)
    private val them = "c".repeat(64)
    private val relayUrl = "wss://groups.example.com"
    private val ref = GroupRef(relayUrl, "studygroup1")
    private val other = GroupRef(relayUrl, "other")
    private val scheduler = TestCoroutineScheduler()
    private val dispatcher = StandardTestDispatcher(scheduler)
    private val account = MutableStateFlow(me)
    private val relays = HashMap<String, MutableList<FakeGroupRelay>>()
    private val marks = HashMap<String, Long>()
    private val saved = HashMap<String, MutableMap<GroupRef, GroupMuteSetting>>()
    private var clock = 1_000_000L
    private var nextId = 0
    private lateinit var g: GroupService
    private lateinit var mute: GroupMute
    private lateinit var unread: GroupUnread

    @Before fun setUp() {
        val config = mockk<ConfigStore>()
        every { config.activeAccountHexPubkey } returns account
        g = GroupService(FakePrefs(), config, null, dispatcher, dispatcher) { false }
        g.connect = { url -> FakeGroupRelay(url).also { relays.getOrPut(url) { mutableListOf() } += it } }
        g.verify = { true }
        g.readList = { listOf(GroupWireEvent.of("1".repeat(64), me, 100, 10009, listOf(listOf("group", "studygroup1", relayUrl, "Study")), "")) }
        g.fetchRelayKey = { "a".repeat(64) }
        mute = GroupMute(
            g,
            { acct -> saved[acct].orEmpty().toMap() },
            { acct, r, s ->
                val m = saved.getOrPut(acct) { mutableMapOf() }
                if (s.mode == Mode.ON) m.remove(r) else m[r] = s
            },
            { clock },
            dispatcher,
        )
        unread = GroupUnread(
            g,
            { acct, refs -> refs.mapNotNull { r -> marks["$acct|${r.groupId}"]?.let { r to it } }.toMap() },
            { acct, m -> m.forEach { (r, at) -> marks["$acct|${r.groupId}"] = at } },
            dispatcher,
            mute.muted,
        )
    }

    private fun relay() = relays.getValue(relayUrl).last()
    private fun contentSub() = relay().sent.first { it.startsWith("[\"REQ\"") && it.contains("\"#h\"") }
        .substringAfter("[\"REQ\",\"").substringBefore('"')
    private fun chat(at: Long): String {
        val id = (++nextId).toString().padStart(64, '0')
        return """["EVENT","${contentSub()}",{"id":"$id","pubkey":"$them","created_at":$at,"kind":9,"tags":[["h","studygroup1"]],"content":"hi $at","sig":""}]"""
    }

    private fun TestScope.unreadMessage() {
        g.start(); runCurrent()
        relay().relay(chat(100))
        relay().relay("""["EOSE","${contentSub()}"]""")
        runCurrent()
        relay().relay(chat(200)); runCurrent()
    }

    @Test fun aMutedGroupStaysUnreadInItsRowButLeavesTheMessagesDot() = runTest(scheduler) {
        unreadMessage()
        assertTrue(unread.any.value)
        mute.set(ref, GroupMuteSetting(Mode.MUTED)); runCurrent()
        assertEquals("its row still shows something new", setOf(ref), unread.unread.value)
        assertFalse("but the Messages dot goes out", unread.any.value)
        assertFalse(mute.allowsAlert(ref, mentionsMe = true))
        mute.set(ref, GroupMuteSetting.ON); runCurrent()
        assertTrue("unmuting lights the dot again", unread.any.value)
        assertTrue(mute.allowsAlert(ref, mentionsMe = false))
    }

    @Test fun aTimedMuteLapsesOnItsOwnAndTheDotComesBack() = runTest(scheduler) {
        unreadMessage()
        mute.set(ref, GroupMuteRule.choices(clock)[2].second); runCurrent()
        assertFalse(unread.any.value)
        clock += GroupMuteRule.HOUR
        advanceTimeBy(GroupMuteRule.HOUR * 1000 + 1); runCurrent()
        assertTrue("an hour later it's On again", unread.any.value)
        assertEquals(emptySet<GroupRef>(), mute.muted.value)
        assertEquals(Mode.ON, mute.setting(ref).mode)
    }

    @Test fun settingsArePerAccountAndComeBackFromTheStore() = runTest(scheduler) {
        g.start(); runCurrent()
        mute.set(ref, GroupMuteSetting(Mode.MENTIONS))
        assertEquals(GroupMuteSetting(Mode.MENTIONS), saved[me]?.get(ref))
        account.value = "d".repeat(64); g.start(); runCurrent()
        assertEquals("another account has its own", Mode.ON, mute.setting(ref).mode)
        account.value = me; g.start(); runCurrent()
        assertEquals(Mode.MENTIONS, mute.setting(ref).mode)
        assertTrue("Mentions only rings for a mention", mute.allowsAlert(ref, mentionsMe = true))
        assertFalse("and nothing else", mute.allowsAlert(ref, mentionsMe = false))
        assertTrue("Mentions only keeps the dot", mute.muted.value.isEmpty())
    }

    @Test fun ruleModesAndLapse() {
        val now = 500L
        assertTrue(GroupMuteRule.allowsAlert(null, now, mentionsMe = false))
        assertFalse(GroupMuteRule.allowsAlert(GroupMuteSetting(Mode.MUTED), now, mentionsMe = true))
        assertFalse(GroupMuteRule.allowsAlert(GroupMuteSetting(Mode.MUTED, now + 1), now, mentionsMe = false))
        assertTrue("a lapsed mute is On", GroupMuteRule.allowsAlert(GroupMuteSetting(Mode.MUTED, now), now, mentionsMe = false))
        assertTrue(GroupMuteRule.allowsAlert(GroupMuteSetting(Mode.MENTIONS), now, mentionsMe = true))
        assertFalse(GroupMuteRule.allowsAlert(GroupMuteSetting(Mode.MENTIONS), now, mentionsMe = false))
        val settings = mapOf(ref to GroupMuteSetting(Mode.MUTED, now + 60), other to GroupMuteSetting(Mode.MENTIONS))
        assertEquals(setOf(ref), GroupMuteRule.mutedNow(settings, now))
        assertEquals(now + 60, GroupMuteRule.nextLapse(settings, now))
        assertNull(GroupMuteRule.nextLapse(settings, now + 60))
    }

    @Test fun choicesLabelsAndChecks() {
        val now = 1_000L
        val choices = GroupMuteRule.choices(now)
        assertEquals(listOf("On", "Mentions only", "Mute for 1 hour", "Mute for 8 hours", "Mute until I turn it back on"), choices.map { it.first })
        assertEquals(now + 3_600, choices[2].second.until)
        assertEquals(now + 8 * 3_600, choices[3].second.until)
        assertNull(choices[4].second.until)
        choices.forEachIndexed { i, (_, s) -> assertTrue("row $i checks itself", GroupMuteRule.isChoice(i, s, now)) }
        assertEquals("Muted for 1 h", GroupMuteRule.label(choices[2].second, now))
        assertEquals("Muted for 8 h", GroupMuteRule.label(choices[3].second, now))
        assertEquals("Muted", GroupMuteRule.label(choices[4].second, now))
        assertEquals("On", GroupMuteRule.label(choices[3].second, now + 8 * 3_600))
    }

    @Test fun storedFormRoundTrips() {
        listOf(GroupMuteSetting(Mode.MUTED), GroupMuteSetting(Mode.MUTED, 1_796_642_460), GroupMuteSetting(Mode.MENTIONS)).forEach {
            assertEquals(it, GroupMuteRule.decode(GroupMuteRule.encode(it)))
        }
        assertNull(GroupMuteRule.decode("LOUD:"))
        assertNull(GroupMuteRule.decode("MUTED:soon"))
        assertNull(GroupMuteRule.decode("MUTED"))
        assertEquals(ref, GroupMute.refOf(GroupMute.key(me, ref).removePrefix("mute:$me:")))
        assertNull(GroupMute.refOf("wss://x|"))
    }

    @Test fun theDotsGroupHalfSkipsMutedGroups() {
        assertTrue(GroupUnread.anyAlerting(setOf(ref, other), setOf(ref)))
        assertFalse(GroupUnread.anyAlerting(setOf(ref), setOf(ref)))
        assertFalse(GroupUnread.anyAlerting(emptySet(), emptySet()))
    }

    @Test fun mentionsMatchTheAccountOnly() {
        assertTrue(GroupMessageAlerts.mentions(me, listOf(them, me.uppercase())))
        assertFalse(GroupMessageAlerts.mentions(me, listOf(them)))
        assertFalse("no account, no mention", GroupMessageAlerts.mentions("", listOf("")))
    }
}
