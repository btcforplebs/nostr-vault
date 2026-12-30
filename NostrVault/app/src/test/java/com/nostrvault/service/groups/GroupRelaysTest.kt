package com.nostrvault.service.groups

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.groups.GroupInfo
import com.nostrvault.data.model.groups.GroupList10009
import com.nostrvault.data.model.groups.GroupMessage
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.model.groups.GroupWireEvent
import com.nostrvault.data.model.groups.RelayPageInfo
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestCoroutineScheduler
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The relay row of Messages: its order, its counts, and the copy that draws it before any relay answers. */
@OptIn(ExperimentalCoroutinesApi::class)
class GroupRelaysTest {
    private val trail = "wss://trail.example"
    private val harbor = "wss://harbor.example"
    private val walkers = GroupRef(trail, "walkers")
    private val seeds = GroupRef(trail, "seeds")
    private val boats = GroupRef(harbor, "boats")
    private val entries = listOf(walkers, boats, seeds).map { GroupList10009.Entry(it, null) }

    private fun msg(at: Long, mine: Boolean = false) = GroupMessage("id$at", "p", "secret words", at, 9, mine)
    private fun info(ref: GroupRef, name: String, picture: String = "") = GroupInfo(ref, name, picture, "", isPrivate = false, isClosed = false)
    private fun state(vararg m: GroupMessage, loaded: Boolean = true, info: GroupInfo? = null, live: List<String>? = null) =
        GroupService.GroupState(messages = m.toList(), loaded = loaded, info = info, live = live)
    private fun build(
        states: Map<GroupRef, GroupService.GroupState> = emptyMap(), marks: Map<GroupRef, Long> = emptyMap(), muted: Set<GroupRef> = emptySet(),
        saved: Map<String, GroupRelayRows.Saved> = emptyMap(), pages: Map<String, RelayPageStore.Entry> = emptyMap(),
    ) = GroupRelayRows.build(entries, states, marks, muted, pages, saved)

    @Test fun newestActivityFirstRelaysAndTheirChats() {
        val rows = build(mapOf(walkers to state(msg(10)), seeds to state(msg(30)), boats to state(msg(20))))
        assertEquals(listOf(trail, harbor), rows.map { it.url })
        assertEquals(listOf(seeds, walkers), rows[0].chats.map { it.ref })
        assertEquals(listOf(harbor, trail), build(mapOf(boats to state(msg(99)), walkers to state(msg(10)))).map { it.url })
        assertEquals("nothing known: the list's order", listOf(trail, harbor), build().map { it.url })
    }

    @Test fun aRelayCountsWhatOthersSentSinceYouReadAndLeavesMutedChatsOut() {
        val states = mapOf(walkers to state(msg(10), msg(20), msg(30), msg(31, mine = true)), seeds to state(msg(5), msg(6)))
        val marks = mapOf(walkers to 10L, seeds to 0L)
        assertEquals(4, build(states, marks).first { it.url == trail }.newCount)
        val muted = build(states, marks, muted = setOf(walkers)).first { it.url == trail }
        assertEquals(2, muted.newCount)
        assertEquals("its own row still says so", 2, muted.chats.first { it.ref == walkers }.newCount)
        assertEquals("no mark yet is nothing new", 0, build(states).first { it.url == trail }.newCount)
        assertEquals(listOf("7", "99", "99+"), listOf(7, 99, 100).map(RelayChats::countText))
    }

    @Test fun peopleInVoiceAddUp() {
        assertEquals(3, build(mapOf(walkers to state(live = listOf("a", "b")), seeds to state(live = listOf("c")))).first { it.url == trail }.live)
    }

    @Test fun theSavedCopyStandsInOnlyUntilTheRelayAnswers() {
        val saved = mapOf(GroupRelayRows.key(boats) to GroupRelayRows.Saved("Boats", "https://x.example/b.png", 50, 4))
        val before = build(mapOf(boats to state(loaded = false), walkers to state(msg(40))), saved = saved)
        assertEquals(harbor, before.first().url)
        with(before.first().chats.single()) { assertEquals(listOf("Boats", "https://x.example/b.png", 50L, 4), listOf(name, pictureUrl, lastAt, newCount)) }
        val after = build(mapOf(boats to state(msg(60), info = info(boats, "Harbor Boats"))), marks = mapOf(boats to 60L), saved = saved)
        with(after.first().chats.single()) { assertEquals(listOf("Harbor Boats", null, 60L, 0), listOf(name, pictureUrl, lastAt, newCount)) }
    }

    @Test fun aRelayGoesByItsOwnNameOrItsHost() {
        val pages = mapOf(trail to RelayPageStore.Entry(RelayPageInfo(name = "Trailhead", icon = "https://x.example/t.png"), usedAt = 1))
        val rows = build(pages = pages).associateBy { it.url }
        assertEquals("Trailhead" to "https://x.example/t.png", rows.getValue(trail).let { it.name to it.iconUrl })
        assertEquals("harbor.example" to null, rows.getValue(harbor).let { it.name to it.iconUrl })
    }

    // ── The service ──

    private val me = "b".repeat(64)
    private val other = "d".repeat(64)
    private val scheduler = TestCoroutineScheduler()
    private val dispatcher = StandardTestDispatcher(scheduler)
    private val account = MutableStateFlow(me)
    private val prefs = FakePrefs()
    private val dialled = mutableListOf<FakeGroupRelay>()

    private fun service(reachable: Boolean): GroupService {
        val config = mockk<ConfigStore>()
        every { config.activeAccountHexPubkey } returns account
        return GroupService(prefs, config, null, dispatcher, dispatcher) { false }.also { g ->
            g.connect = { url -> FakeGroupRelay(url).also { it.reachable = reachable; dialled += it } }
            g.verify = { true }
            g.readList = { who ->
                if (who == me) listOf(GroupWireEvent.of("1".repeat(64), me, 100, 10009, listOf(listOf("group", "walkers", trail, "Walkers")), "")) else null
            }
            g.fetchRelayKey = { "a".repeat(64) }
        }
    }
    private fun rows(g: GroupService) = GroupRelays(g, MutableStateFlow(mapOf(walkers to 100L)), MutableStateFlow(emptySet()), dispatcher, dispatcher)

    @Test fun rowsAreSavedWithoutAWordOfAMessageAndDrawTheNextLaunch() = runTest(scheduler) {
        val g = service(reachable = true)
        val relays = rows(g)
        g.start(); runCurrent()
        val relay = dialled.single()
        val sub = relay.sent.first { it.startsWith("[\"REQ\"") && it.contains("\"#h\"") }.substringAfter("[\"REQ\",\"").substringBefore('"')
        for (at in listOf(100, 200, 300)) relay.relay(
            """["EVENT","$sub",{"id":"${at.toString().padStart(64, '0')}","pubkey":"${"c".repeat(64)}","created_at":$at,"kind":9,"tags":[["h","walkers"]],"content":"secret words","sig":""}]""",
        )
        relay.relay("""["EOSE","$sub"]"""); runCurrent()
        assertEquals(2, relays.relays.value.single().newCount)
        assertEquals("drawing the row dials nothing more", 1, dialled.size)
        advanceTimeBy(1_500); runCurrent()
        val saved = prefs.map["groups.rows.v1.$me"] as String
        assertFalse("secret" in saved)

        val next = service(reachable = false)
        val again = rows(next)
        next.start(); runCurrent()
        with(again.relays.value.single()) { assertEquals(listOf("Walkers", 300L, 2), listOf(chats.single().name, chats.single().lastAt, newCount)) }
    }

    @Test fun anotherAccountNeverSeesTheRowsAndARemovedOneLeavesNone() = runTest(scheduler) {
        val g = service(reachable = true)
        val relays = rows(g)
        g.start(); advanceTimeBy(1_500); runCurrent()
        assertEquals(1, relays.relays.value.size)
        account.value = other
        advanceTimeBy(1_500); runCurrent()
        assertTrue(relays.relays.value.isEmpty())
        assertTrue("groups.rows.v1.$me" in prefs.map)
        account.value = me; runCurrent()
        g.forgetAccount(me)
        advanceTimeBy(5_000); runCurrent()
        assertFalse("groups.rows.v1.$me" in prefs.map)
    }
}
