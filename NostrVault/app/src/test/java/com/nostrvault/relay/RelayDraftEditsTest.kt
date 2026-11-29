package com.nostrvault.relay

import com.nostrvault.relay.RelayMatrix.Job
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Settings > Relays edits on Android: the bug review of 2026-11-28 (D1, D4, and the
 * `:443` drift; RESEARCH/NV_SETTINGS_RELAYS_BUG_REVIEW_2026_11_28.md, Tidy's proofs).
 */
class RelayDraftEditsTest {

    private val damus = "wss://relay.damus.io"
    private val primal = "wss://relay.primal.net"
    private val land = "wss://nostr.land"

    private val lists = RelayMatrix.Lists(
        read = listOf(damus, primal),
        write = listOf(damus),
        dms = listOf(damus, "wss://relay.btcforplebs.com"),
        search = listOf("wss://search.nos.today"),
        import = emptyList(),
    )

    private fun key(u: String) = RelayMatrix.key(u)

    // D1: Read turned off while checking stays off when the lookup finds Read already off.
    @Test fun `a dot tapped while checking lands as it was set`() {
        val opening = RelayDraft.start(lists, RelayDraft.Published(read = listOf(land), write = listOf(land)))
        assertTrue(Job.READ in RelayDraft.jobs(opening.draft, key(land)))
        // What the ViewModel records for the tap: on decided at tap time.
        val on = Job.READ !in RelayDraft.jobs(opening.draft, key(land))
        val tap: (RelayDraft.State) -> RelayDraft.State = { RelayDraft.set(it, key(land), Job.READ, on) }
        val looked = RelayDraft.start(
            lists, RelayDraft.Published(write = listOf(land), relayListKnown = true, dmListKnown = true),
        )
        assertEquals(setOf(Job.WRITE), RelayDraft.jobs(RelayDraft.replay(looked, listOf(tap)).draft, key(land)))
    }

    @Test fun `toggle still flips one job`() {
        val s = RelayDraft.start(lists, RelayDraft.Published())
        assertTrue(Job.WRITE !in RelayDraft.jobs(RelayDraft.toggle(s, key(damus), Job.WRITE).draft, key(damus)))
    }

    // D4: a home-network relay is kept on this device, and the Save sheet says so.
    @Test fun `an added LAN relay is a device-only row the Save sheet lists`() {
        val published = RelayDraft.Published(read = listOf(land), write = listOf(land), relayListKnown = true, dmListKnown = true)
        val lan = RelayMatrix.relayURL("ws://192.168.1.20:4869")!!
        val s = RelayDraft.add(RelayDraft.start(lists, published), lan, setOf(Job.READ, Job.WRITE))
        assertEquals(RelayDraft.Section.DEFAULTS, s.layout.first { it.key == key(lan) }.section)
        assertEquals(1, RelayDraft.changeCount(s))
        val plan = RelayDraft.plan(s, ownRelay = "", ownInbox = "")
        assertNull(plan.relayListTags)
        assertEquals(setOf(Job.READ, Job.WRITE), plan.localChanges.single { key(it.url) == key(lan) }.added)
    }

    // Drift: wss://x:443 and wss://x are one relay.
    @Test fun `the default port is one relay with the bare address`() {
        assertEquals(key("wss://relay.example.com"), key("wss://Relay.Example.com:443/"))
        assertEquals(key("ws://relay.example.com"), key("ws://relay.example.com:80"))
        assertEquals("wss://relay.example.com/inbox", key("wss://relay.example.com:443/inbox"))
        assertTrue(key("wss://relay.example.com:4443") != key("wss://relay.example.com"))
        assertTrue(key("ws://relay.example.com:443") != key("ws://relay.example.com"))
        assertEquals("wss://[::1]", key("wss://[::1]:443"))
    }

    @Test fun `adding the 443 spelling of a listed relay keeps its row`() {
        val published = RelayDraft.Published(read = listOf(land), write = listOf(land), relayListKnown = true, dmListKnown = true)
        val s0 = RelayDraft.start(lists, published)
        val s = RelayDraft.add(s0, "wss://nostr.land:443", setOf(Job.READ))
        assertEquals(s0.layout, s.layout)
        assertEquals(0, RelayDraft.changeCount(s))
    }

    @Test fun `removing a DM relay published as 443 removes it`() {
        val out = RelayDraft.rebaseDMList(
            before = listOf("wss://inbox.nostr.wine"), after = emptyList(),
            newest = listOf(listOf("relay", "wss://inbox.nostr.wine:443")),
        )
        assertEquals(emptyList<List<String>>(), out)
    }

    @Test fun `a 10002 rebase treats 443 as the same relay`() {
        val before = listOf(listOf("r", land))
        val after = listOf(listOf("r", land, "write"))
        val newest = listOf(listOf("r", "wss://nostr.land:443"))
        assertEquals(listOf(listOf("r", "wss://nostr.land:443", "write")), RelayDraft.rebaseRelayList(before, after, newest))
    }
}
