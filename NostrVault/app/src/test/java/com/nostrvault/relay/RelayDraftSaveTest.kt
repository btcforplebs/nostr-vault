package com.nostrvault.relay

import com.nostrvault.relay.RelayMatrix.Job
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Settings > Relays Save on Android: the bug review of 2026-11-28 (D2, D3, D5;
 * RESEARCH/NV_SETTINGS_RELAYS_BUG_REVIEW_2026_11_28.md, Tidy's proofs).
 */
class RelayDraftSaveTest {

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

    // D2: no 10050 came back and the indexers didn't settle it: damus keeps DMs.
    @Test fun `an unknown DM list does not strip this device's DM relays`() {
        val published = RelayDraft.Published(
            read = listOf(damus), write = listOf(damus), dms = emptyList(),
            relayListKnown = true, dmListKnown = false,
        )
        val s = RelayDraft.start(lists, published)
        assertTrue(s.draft.dms.any { key(it) == key(damus) })
        // A Search edit then saves DMs as they were.
        val edited = RelayDraft.toggle(s, key(damus), Job.SEARCH)
        assertEquals(lists.dms.map(::key).toSet(), edited.draft.dms.map(::key).toSet())
        assertEquals(emptyList<RelayDraft.Change>(), RelayDraft.plan(edited, "", "").dmChanges)
    }

    // A settled "no list" still counts: his relays have no DMs then.
    @Test fun `a known empty DM list still sets DMs on his relays`() {
        val published = RelayDraft.Published(read = listOf(damus), write = listOf(damus), relayListKnown = true, dmListKnown = true)
        val s = RelayDraft.start(lists, published)
        assertTrue(s.draft.dms.none { key(it) == key(damus) })
    }

    // D3: an old build's ["r", url] 10050.
    @Test fun `removing a relay from an r-tagged DM list removes it`() {
        val x = "wss://inbox.nostr.wine"
        val y = "wss://auth.nostr1.com"
        val out = RelayDraft.rebaseDMList(before = listOf(x, y), after = listOf(y), newest = listOf(listOf("r", x), listOf("r", y)))
        assertEquals(listOf(listOf("relay", y)), out)
    }

    @Test fun `an r-tagged DM list is rewritten as relay tags, each relay once, other tags kept`() {
        val out = RelayDraft.relayTagged(listOf(listOf("r", land), listOf("relay", "wss://nostr.land/"), listOf("alt", "x")))
        assertEquals(listOf(listOf("relay", land), listOf("alt", "x")), out)
    }

    // D5: an edit kept on this device (list unknown at Save) shows on reopen and isn't undone.
    @Test fun `a relay-list edit kept on this device survives reopening`() {
        val cached = RelayDraft.Published(read = listOf(land), write = listOf(land), relayListAt = 100, dmListKnown = true)
        val s1 = RelayDraft.toggle(RelayDraft.start(lists, cached), key(land), Job.READ)
        val plan = RelayDraft.plan(s1, "", "")
        assertTrue(plan.relayListHeld)
        assertNull(plan.relayListTags)
        // Save stamped the device lists at 200; the lookup still finds the copy from 100.
        val device = RelayDraft.DeviceStamps(relayListAt = 200)
        val reopened = RelayDraft.start(s1.draft, cached, device = device)
        assertEquals(setOf(Job.WRITE), RelayDraft.jobs(reopened.draft, key(land)))
        // Known now, still older than the device's edit: the device's copy shows, and
        // the next Read/Write edit publishes the kept change with it.
        val known = cached.copy(relayListKnown = true)
        val again = RelayDraft.start(s1.draft, known, device = device)
        assertEquals(setOf(Job.WRITE), RelayDraft.jobs(again.draft, key(land)))
        val next = RelayDraft.add(again, "wss://new.example", setOf(Job.READ))
        val tags = RelayDraft.plan(next, "", "").relayListTags
        assertNotNull(tags)
        assertTrue(listOf("r", land, "write") in tags!!)
    }

    // A copy published after the device's edit wins again.
    @Test fun `a newer published list goes over the device's lists`() {
        val published = RelayDraft.Published(read = listOf(land), write = listOf(land), relayListKnown = true, relayListAt = 300)
        val s = RelayDraft.start(lists.copy(write = listOf(damus)), published, device = RelayDraft.DeviceStamps(relayListAt = 200))
        assertEquals(setOf(Job.READ, Job.WRITE), RelayDraft.jobs(s.draft, key(land)))
    }

    @Test fun `a DM edit kept on this device survives reopening`() {
        val published = RelayDraft.Published(dms = listOf(damus, primal), dmListKnown = true, dmListAt = 100)
        val device = RelayDraft.DeviceStamps(dmsAt = 200)
        val s = RelayDraft.start(lists.copy(dms = listOf(primal)), published, device = device)
        assertTrue(s.draft.dms.none { key(it) == key(damus) })
    }

    // Tron #2742: the pre-stamp migration (OwnRelayList.adopting) stamps an upgraded install's
    // relayListUpdatedAt without adopting anything. That stamp must not let a device copy that
    // never joined the published relays win: the next Read/Write edit would publish them away.
    @Test fun `an UpdatedAt stamp alone does not drop published relays`() {
        val cfg = HavenConfig(feedRelays = listOf(damus), blastrRelays = listOf(damus), relayListUpdatedAt = 200)
        val published = RelayDraft.Published(
            read = listOf(damus, land, primal), write = listOf(damus, land, primal),
            relayListKnown = true, dmListKnown = true, relayListAt = 100,
        )
        val s = RelayDraft.start(RelayMatrix.lists(cfg), published, device = RelayDraft.stamps(cfg))
        val edited = RelayDraft.toggle(s, key(damus), Job.WRITE)
        val plan = RelayDraft.plan(edited, "", "")
        val urls = plan.relayListTags!!.map { key(it[1]) }.toSet()
        assertTrue(key(land) in urls && key(primal) in urls)
        assertTrue(plan.relayListChanges.none { key(it.url) == key(land) || key(it.url) == key(primal) })
    }

    @Test fun `only the held stamps reach overlays`() {
        val cfg = HavenConfig(relayListUpdatedAt = 200, dmRelaysUpdatedAt = 200)
        assertEquals(RelayDraft.DeviceStamps(), RelayDraft.stamps(cfg))
        assertEquals(RelayDraft.DeviceStamps(300, 400), RelayDraft.stamps(cfg.copy(relayListHeldAt = 300, dmRelaysHeldAt = 400)))
    }

    @Test fun `adopting a published list clears the held stamp`() {
        val cfg = HavenConfig(relayListUpdatedAt = 100, relayListHeldAt = 100)
        val out = OwnRelayList.adopting(cfg, listOf(land), listOf(land), publishedAt = 150, now = 200)
        assertNull(out.relayListHeldAt)
    }
}
