package com.nostrvault.ui.screens.settings

import com.nostrvault.relay.RelayDraft
import com.nostrvault.relay.RelayMatrix
import com.nostrvault.relay.RelayMatrix.Job
import com.nostrvault.ui.screens.settings.RelaysPageModel.Fix
import com.nostrvault.ui.screens.settings.RelaysPageModel.RelayList
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The one-page Relays rules (RESEARCH/NV_RELAY_SETTINGS_SIMPLE_2026_12_11.md), twin of web relays-one-page.test.mjs. */
class RelaysPageModelTest {
    private val a = "wss://a.example"
    private val b = "wss://b.example"
    private val primal = RelayMatrix.recommendedRelays[0]
    private val plebs = RelayMatrix.recommendedRelays[1]

    private fun state(
        read: List<String>, write: List<String>, dms: List<String>,
        known: Boolean = true, dmKnown: Boolean = known, kept: List<List<String>> = emptyList(),
    ): RelayDraft.State {
        val lists = RelayMatrix.Lists(read, write, dms, emptyList(), emptyList())
        val published = RelayDraft.Published(read = read, write = write, dms = dms, relayListKnown = known, dmListKnown = dmKnown, kept = kept)
        return RelayDraft.start(lists, published, emptyList(), RelayDraft.DeviceStamps())
    }

    private fun urls(s: RelayDraft.State, list: RelayList) = RelaysPageModel.entries(s, list).filter { !it.removed }.map { it.url }

    @Test fun `a relay in two lists shows in each, and only there`() {
        val s = state(read = listOf(a), write = listOf(a, b), dms = listOf(b))
        assertEquals(listOf(a, b), urls(s, RelayList.POSTS))
        assertEquals(listOf(a), urls(s, RelayList.READ))
        assertEquals(listOf(b), urls(s, RelayList.MESSAGES))
    }

    @Test fun `removing from one list strikes it there with Undo and leaves the other lists alone`() {
        var s = state(read = listOf(a), write = listOf(a), dms = listOf(a))
        val key = RelayMatrix.key(a)
        s = RelayDraft.set(s, key, Job.WRITE, false)
        assertEquals(listOf(RelaysPageModel.Entry(key, a, true)), RelaysPageModel.entries(s, RelayList.POSTS))
        assertEquals(listOf(a), urls(s, RelayList.READ))
        assertEquals(listOf(a), urls(s, RelayList.MESSAGES))
        s = RelaysPageModel.undo(s, key, RelayList.POSTS)
        assertEquals(listOf(a), urls(s, RelayList.POSTS))
        assertEquals(0, RelayDraft.changeCount(s))
    }

    @Test fun `a relay added and taken out before Save just goes`() {
        var s = state(read = listOf(a), write = listOf(a), dms = listOf(a))
        s = RelayDraft.add(s, b, setOf(Job.WRITE))
        assertEquals(listOf(a, b), urls(s, RelayList.POSTS))
        s = RelayDraft.set(s, RelayMatrix.key(b), Job.WRITE, false)
        assertEquals(listOf(RelaysPageModel.Entry(RelayMatrix.key(a), a, false)), RelaysPageModel.entries(s, RelayList.POSTS))
    }

    @Test fun `remove from all lists keeps search and import`() {
        val lists = RelayMatrix.Lists(listOf(a), listOf(a), listOf(a), listOf(a), emptyList())
        val s0 = RelayDraft.start(lists, RelayDraft.Published(read = listOf(a), write = listOf(a), dms = listOf(a), relayListKnown = true, dmListKnown = true))
        val s = RelaysPageModel.removeFromAll(s0, RelayMatrix.key(a))
        assertEquals(setOf(Job.SEARCH), RelayDraft.jobs(s.draft, RelayMatrix.key(a)))
        RelayList.entries.forEach { assertTrue(RelaysPageModel.entries(s, it).single().removed) }
    }

    @Test fun `health is worst first and reads the saved lists, not the draft`() {
        val ok = state(read = listOf(a), write = listOf(a), dms = listOf(a))
        fun h(s: RelayDraft.State, online: Boolean = true, checking: Boolean = false, statuses: List<Boolean?> = listOf(true)) =
            RelaysPageModel.health(online, checking, RelaysPageModel.unchecked(s), RelaysPageModel.saved(s), statuses).id
        assertEquals("fine", h(ok))
        assertEquals("offline", h(ok, online = false))
        assertEquals("checking", h(ok, checking = true))
        assertEquals("checking", h(ok, statuses = listOf(null)))
        assertEquals("noneAnswering", h(ok, statuses = listOf(false)))
        assertEquals("fine", h(ok, statuses = listOf(false, true)))
        assertEquals("noPosts", h(state(read = listOf(a), write = emptyList(), dms = listOf(a))))
        assertEquals("noInbox", h(state(read = listOf(a), write = listOf(a), dms = emptyList())))
        // An unsaved removal doesn't turn the line red: it reads what was published.
        assertEquals("fine", h(RelayDraft.set(ok, RelayMatrix.key(a), Job.WRITE, false)))
    }

    @Test fun `an unsettled lookup says couldn't check, with Check again, never no relays`() {
        val s = state(read = emptyList(), write = emptyList(), dms = emptyList(), known = false)
        val line = RelaysPageModel.health(true, false, RelaysPageModel.unchecked(s), RelaysPageModel.saved(s), emptyList())
        assertEquals("unchecked", line.id)
        assertTrue(line.check)
        assertNull(line.fix)
        assertEquals(RelaysPageModel.Health.UNCHECKED, line.text)
    }

    @Test fun `the fix adds the missing recommended relays to the lists it names, never replacing`() {
        val s = state(read = listOf(a), write = listOf(a), dms = emptyList())
        val (next, added) = RelaysPageModel.addRecommended(s, Fix.MESSAGES)
        assertEquals(RelayMatrix.recommendedRelays, added)
        assertEquals(listOf(primal, plebs), urls(next, RelayList.MESSAGES))
        assertEquals(listOf(a), urls(next, RelayList.POSTS))
        assertEquals(listOf(a), urls(next, RelayList.READ))
        // Already there: nothing to add.
        assertTrue(RelaysPageModel.addRecommended(next, Fix.MESSAGES).second.isEmpty())
    }

    @Test fun `the fix for no answers adds the starters to all three lists`() {
        val s = state(read = listOf(a), write = listOf(a), dms = listOf(a))
        val (next, _) = RelaysPageModel.addRecommended(s, Fix.ALL)
        RelayList.entries.forEach { assertEquals(listOf(a, primal, plebs), urls(next, it)) }
        val plan = RelayDraft.plan(next, "", "")
        assertTrue(plan.relayListTags != null && plan.dmRelays != null)
        assertNull(RelaysPageModel.fixProblem(next, plan))
    }

    @Test fun `the fix refuses what Save would block (Tron 3508 3)`() {
        // The 10050 lookup didn't settle: Save would keep it here, so the fix can't say "Add and publish".
        val s = state(read = listOf(a), write = listOf(a), dms = emptyList(), dmKnown = false)
        val (next, added) = RelaysPageModel.addRecommended(s, Fix.MESSAGES)
        assertFalse(added.isEmpty())
        assertEquals(RelaysPageModel.Health.UNCHECKED, RelaysPageModel.fixProblem(next, RelayDraft.plan(next, "", "")))
        // And a draft Save would block (no relay for mentions) blocks the fix too.
        val noRead = RelayDraft.set(state(read = listOf(a), write = listOf(a), dms = listOf(a)), RelayMatrix.key(a), Job.READ, false)
        val (n2, _) = RelaysPageModel.addRecommended(noRead, Fix.POSTS)
        assertEquals(RelaysPageModel.Words.NO_MENTIONS, RelaysPageModel.fixProblem(n2, RelayDraft.plan(n2, "", "")))
    }

    @Test fun `the posts fix on an account with no list adds reading relays too (iOS 3796)`() {
        val s = state(read = emptyList(), write = emptyList(), dms = listOf(a))
        val (next, _) = RelaysPageModel.addRecommended(s, Fix.POSTS)
        assertEquals(listOf(primal, plebs), urls(next, RelayList.POSTS))
        assertEquals(listOf(primal, plebs), urls(next, RelayList.READ))
        assertNull(RelaysPageModel.fixProblem(next, RelayDraft.plan(next, "", "")))
        // With reading relays already there, the posts fix adds only posts.
        val (n2, _) = RelaysPageModel.addRecommended(state(read = listOf(a), write = emptyList(), dms = listOf(a)), Fix.POSTS)
        assertEquals(listOf(a), urls(n2, RelayList.READ))
    }

    @Test fun `save rules judge only a list that changed`() {
        val s = state(read = listOf(a), write = listOf(a), dms = listOf(a))
        assertNull(RelaysPageModel.saveProblem(s))
        val key = RelayMatrix.key(a)
        assertEquals(RelaysPageModel.Words.NO_POSTS, RelaysPageModel.saveProblem(RelayDraft.set(s, key, Job.WRITE, false)))
        assertEquals(RelaysPageModel.Words.NEEDS_ONE, RelaysPageModel.saveProblem(RelayDraft.set(s, key, Job.DMS, false)))
        // A DM inbox that was already empty isn't blocked by a 10002 edit.
        val noInbox = state(read = listOf(a), write = listOf(a), dms = emptyList())
        assertNull(RelaysPageModel.saveProblem(RelayDraft.add(noInbox, b, setOf(Job.WRITE))))
    }

    @Test fun `a fix that publishes keeps the published entries it can't show, and the rebase keeps the fipsmesh tag`() {
        val kept = listOf(listOf("r", "ws://192.168.1.5:3355"))
        val s = state(read = listOf(a), write = listOf(a), dms = listOf(a), kept = kept)
        val (next, _) = RelaysPageModel.addRecommended(s, Fix.ALL)
        val tags = RelayDraft.plan(next, "", "").relayListTags!!
        assertTrue(kept.single() in tags)
        // Save rebases onto the newest copy; a Vault's mesh entry there goes out again (LEAN §0.3).
        val mesh = listOf("fipsmesh", "fipsmesh://npub1example/", "write")
        val newest = listOf(listOf("r", a), mesh) + kept
        val out = RelayDraft.rebaseRelayList(s.published.relayListBefore, tags, newest)
        assertTrue(mesh in out)
        assertTrue(listOf("r", primal) in out)
    }

    @Test fun `start over turns yours off and the starters on everywhere`() {
        val s = com.nostrvault.relay.RelaysSimple.usingRecommended(state(read = listOf(a), write = listOf(a), dms = listOf(a)))
        RelayList.entries.forEach { list ->
            assertEquals(listOf(primal, plebs), urls(s, list))
            assertTrue(RelaysPageModel.entries(s, list).single { it.url == a }.removed)
        }
    }

    @Test fun `recommended starters drop out once in all three lists`() {
        val s = state(read = listOf(primal), write = listOf(primal), dms = emptyList())
        assertEquals(listOf(primal, plebs), RelaysPageModel.starters(s) { false })
        val all = RelayDraft.add(s, primal, setOf(Job.DMS))
        assertEquals(listOf(plebs), RelaysPageModel.starters(all) { false })
        assertEquals(emptyList<String>(), RelaysPageModel.starters(all) { it == plebs })
    }

    @Test fun `a private address goes device-only, a public one to the list`() {
        assertEquals(RelaysPageModel.Typed.Public("wss://relay.example.com"), RelaysPageModel.typed("relay.example.com"))
        assertTrue(RelaysPageModel.typed("ws://192.168.1.5:3355") is RelaysPageModel.Typed.DeviceOnly)
        assertEquals(RelaysPageModel.Typed.Invalid, RelaysPageModel.typed("not a relay"))
        val s = RelayDraft.add(state(read = listOf(a), write = listOf(a), dms = listOf(a)), "ws://192.168.1.5:3355", setOf(Job.WRITE))
        assertEquals(listOf(a), urls(s, RelayList.POSTS))
    }

    @Test fun `words match the web twin`() {
        assertEquals("Save (1 change)", RelaysPageModel.Words.save(1))
        assertEquals("Add relay.primal.net and relay.btcforplebs.com?", RelaysPageModel.Health.confirmTitle(RelayMatrix.recommendedRelays.map(RelayMatrix::label)))
        assertTrue(RelaysPageModel.Advanced.START_OVER_CONFIRM.endsWith("Saving removes them from your list."))
        assertEquals("Look-ups · Search", RelaysPageModel.deviceUses(setOf(Job.READ, Job.SEARCH)))
        assertEquals("relay.x.com:443", hostPortOf("wss://relay.x.com"))
    }
}
