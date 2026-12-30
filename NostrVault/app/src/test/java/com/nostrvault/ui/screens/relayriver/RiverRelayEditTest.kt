package com.nostrvault.ui.screens.relayriver

import com.nostrvault.relay.RelayDraft
import com.nostrvault.relay.RelayMatrix
import com.nostrvault.relay.RelayMatrix.Job
import com.nostrvault.ui.screens.relayriver.RiverRelayEdit.Words
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Adding and removing a relay from the river, on My Relays' own draft. */
class RiverRelayEditTest {
    private val a = "wss://a.example.com"
    private val b = "wss://b.example.com"
    private val dm = "wss://dm.example.com"

    private fun state(
        read: List<String> = listOf(a, b), write: List<String> = listOf(a, b), dms: List<String> = listOf(a, dm),
        search: List<String> = listOf(a), vaults: List<List<String>> = emptyList(), known: Boolean = true,
    ) = RelayDraft.start(
        RelayMatrix.Lists(read, write, dms, search, emptyList()),
        RelayDraft.Published(read, write, dms, relayListKnown = known, dmListKnown = known, vaultRelays = vaults),
    )

    private fun plan(s: RelayDraft.State) = RelayDraft.plan(s, ownRelay = "", ownInbox = "")

    @Test fun `remove takes it out of all three lists and leaves every other relay`() {
        val s = state()
        assertNull(RiverRelayEdit.removeProblem(s, a))
        val next = RiverRelayEdit.removing(s, a)
        assertEquals(listOf(b), next.draft.read)
        assertEquals(listOf(b), next.draft.write)
        assertEquals(listOf(dm), next.draft.dms)
        assertEquals("Search is this device's own", listOf(a), next.draft.search)
        assertEquals(listOf(listOf("r", b)), plan(next).relayListTags)
        assertEquals(listOf(dm), plan(next).dmRelays)
    }

    @Test fun `the last relay of a kind stays, and it says which kind`() {
        assertEquals(Words.only(Job.WRITE), RiverRelayEdit.removeProblem(state(write = listOf(a)), a))
        assertEquals(Words.only(Job.READ), RiverRelayEdit.removeProblem(state(read = listOf(a)), a))
        assertEquals(Words.only(Job.DMS), RiverRelayEdit.removeProblem(state(dms = listOf(a)), a))
        assertNull(RiverRelayEdit.removeProblem(state(write = listOf(a)), b))
    }

    @Test fun `a relay the app only falls back to has nothing to remove`() {
        assertEquals(Words.notYours("far.example.com"), RiverRelayEdit.removeProblem(state(), "wss://far.example.com"))
    }

    @Test fun `a list's own spelling is found from the river's`() {
        val s = state(read = listOf("wss://A.example.com/Inbox?key=1", b), write = listOf(b), dms = listOf(dm))
        val id = RiverMap.key("wss://A.example.com/Inbox?key=1")
        assertEquals(setOf(Job.READ), RiverRelayEdit.jobs(s, id))
        assertEquals(listOf(b), RiverRelayEdit.removing(s, id).draft.read)
    }

    @Test fun `add puts it on exactly the lists picked and keeps the rest`() {
        val next = RiverRelayEdit.adding(state(), "wss://new.example.com", setOf(Job.READ, Job.DMS))
        assertEquals(listOf(a, b, "wss://new.example.com"), next.draft.read)
        assertEquals(listOf(a, b), next.draft.write)
        assertEquals(listOf(a, dm, "wss://new.example.com"), next.draft.dms)
        assertTrue(listOf("r", "wss://new.example.com", "read") in plan(next).relayListTags!!)
        assertTrue(listOf("r", a) in plan(next).relayListTags!!)
    }

    @Test fun `a default the app added becomes theirs with only the lists picked`() {
        val lists = RelayMatrix.Lists(listOf(a, "wss://def.example.com"), listOf(a, "wss://def.example.com"), listOf(dm), emptyList(), emptyList())
        val s = RelayDraft.start(lists, RelayDraft.Published(listOf(a), listOf(a), listOf(dm), relayListKnown = true, dmListKnown = true))
        assertNull(RiverRelayEdit.addProblem("def.example.com", s, emptyList(), emptyList()))
        val next = RiverRelayEdit.adding(s, "wss://def.example.com", setOf(Job.READ))
        assertTrue(listOf("r", "wss://def.example.com", "read") in plan(next).relayListTags!!)
    }

    @Test fun `bad addresses and ones already there are refused in plain words`() {
        val s = state(vaults = listOf(listOf("r", "wss://vault.example.com")))
        fun why(typed: String) = RiverRelayEdit.addProblem(typed, s, listOf("wss://bad.example.com"), listOf("", "wss://mac.example.com"))
        for (typed in listOf("hello", "two words.com", "https://a.example.com", "wss://", "wss://me@x.example.com"))
            assertEquals(typed, Words.NOT_AN_ADDRESS, why(typed))
        for (typed in listOf("ws://x.example.com", "192.168.1.4:7777", "localhost:3355")) assertEquals(typed, Words.OWN_NETWORK, why(typed))
        for (typed in listOf("a.example.com", " WSS://A.example.com/ ", "dm.example.com:443")) assertTrue(typed, why(typed)!!.contains("already in your lists"))
        assertEquals(Words.blocked("bad.example.com"), why("bad.example.com"))
        assertEquals(Words.OWN_VAULT, why("vault.example.com"))
        assertEquals(Words.OWN_VAULT, why("mac.example.com"))
        assertNull(why("new.example.com"))
    }

    @Test fun `what stops is named, only what it is used for`() {
        assertEquals("You'll stop reading from and posting to nos.lol.", Words.stops("nos.lol", setOf(Job.WRITE, Job.READ)))
        assertEquals("You'll stop getting messages on nos.lol.", Words.stops("nos.lol", setOf(Job.DMS, Job.SEARCH)))
        assertEquals("You'll stop reading from, posting to and getting messages on nos.lol.", Words.stops("nos.lol", RiverRelayEdit.JOBS.toSet()))
    }

    @Test fun `each card has its own buttons`() {
        val lists = RiverMap.Lists(read = listOf(a), write = listOf(b), messages = listOf(dm), planned = listOf("wss://far.example.com"))
        val ends = RiverMap.ends(lists, listOf("p"), mapOf("p" to listOf("wss://far.example.com", "wss://other.example.com")), emptyMap())
        val map = RiverMap(ends.sources, ends.outlets)
        val yours = listOf(RiverAction.FEED, RiverAction.EDIT, RiverAction.REMOVE)
        fun actions(pick: RiverPick) = RiverCardWords.of(pick, map)!!.actions
        assertEquals(yours, actions(RiverPick.Source(a)))
        assertEquals(yours, actions(RiverPick.Source(dm)))
        assertEquals(yours, actions(RiverPick.Outlet(b)))
        // Read only for the people followed there, or not read at all.
        for (id in listOf("wss://far.example.com", "wss://other.example.com"))
            assertEquals(listOf(RiverAction.FEED, RiverAction.ADD), actions(RiverPick.Source(id)))
    }
}
