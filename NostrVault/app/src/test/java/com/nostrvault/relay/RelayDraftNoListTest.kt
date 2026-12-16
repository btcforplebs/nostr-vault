package com.nostrvault.relay

import com.nostrvault.relay.RelayMatrix.Job
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * A user with no relay list anywhere (Logen "fix fully" 2026-12-16): user.kindpag.es takes ~7.4 s to say "none", so
 * the list never settled and every Save was held on the device. The lookup now waits 10 s and also asks
 * relay.primal.net; when nothing is found anywhere Save asks once and publishes the first list. A list that was found
 * keeps today's guard.
 */
class RelayDraftNoListTest {

    private val damus = "wss://relay.damus.io"
    private val land = "wss://nostr.land"
    private val purple = "wss://purplepag.es"
    private val kind = "wss://user.kindpag.es"
    private val lists = RelayMatrix.Lists(read = listOf(damus), write = listOf(damus), dms = listOf(damus), search = emptyList(), import = emptyList())

    private fun key(u: String) = RelayMatrix.key(u)

    /** The Relays page opened on an account whose lookup found nothing and didn't settle, then added nostr.land. */
    private fun edited(published: RelayDraft.Published) =
        RelayDraft.add(RelayDraft.start(lists, published), land, setOf(Job.READ, Job.WRITE))

    private val noneAnywhere = RelayDraft.Published(dmListKnown = true, relayListNoneFound = true)

    @Test fun `none found with purplepag answering and no copy held is none found`() {
        assertTrue(RelayDraft.noneFound(found = false, ahead = false, answeredBy = listOf(purple), heldAt = null))
        assertTrue(RelayDraft.noneFound(found = false, ahead = false, answeredBy = listOf("wss://user.kindpag.es/"), heldAt = null))
    }

    @Test fun `a copy found, dated ahead, held here, or no indexer answering is not none found`() {
        assertFalse(RelayDraft.noneFound(found = true, ahead = false, answeredBy = listOf(purple, kind), heldAt = null))
        assertFalse(RelayDraft.noneFound(found = false, ahead = true, answeredBy = listOf(purple, kind), heldAt = null))
        assertFalse(RelayDraft.noneFound(found = false, ahead = false, answeredBy = listOf(purple), heldAt = 100))
        // Offline, or only the app's own relays answering: nothing was searched where lists live.
        assertFalse(RelayDraft.noneFound(found = false, ahead = false, answeredBy = listOf(damus, "wss://relay.primal.net"), heldAt = null))
    }

    @Test fun `primal is asked but never settles a none`() {
        assertTrue(RelayDraft.LIST_LOOKUPS.any { key(it) == key("wss://relay.primal.net") })
        assertFalse(RelayDraft.SETTLING_INDEXERS.any { key(it) == key("wss://relay.primal.net") })
        assertTrue(RelayDraft.LIST_LOOKUP_TIMEOUT_MS >= 10_000)
    }

    @Test fun `the lookup ends early only once a copy is found and both indexers answered`() {
        assertTrue(RelayDraft.canEndEarly(found = true, answeredBy = setOf(purple, kind)))
        assertFalse(RelayDraft.canEndEarly(found = true, answeredBy = setOf(purple)))
        assertFalse(RelayDraft.canEndEarly(found = false, answeredBy = setOf(purple, kind)))
    }

    @Test fun `with no list anywhere Save asks once instead of holding silently`() {
        val plan = RelayDraft.plan(edited(noneAnywhere), "", "")
        assertTrue(plan.relayListConfirmable)
        assertTrue(plan.relayListHeld)
        assertNull(plan.relayListTags)
    }

    @Test fun `after the confirm the first relay list is published`() {
        val plan = RelayDraft.plan(edited(noneAnywhere), "", "", confirmedNoList = true)
        val tags = plan.relayListTags!!
        assertTrue(tags.any { key(it[1]) == key(land) })
        assertFalse(plan.relayListHeld)
        assertFalse(plan.relayListConfirmable)
    }

    @Test fun `a list that exists but didn't settle keeps today's guard, even confirmed`() {
        val found = RelayDraft.Published(read = listOf(damus), write = listOf(damus), dmListKnown = true, relayListAt = 100)
        val plan = RelayDraft.plan(edited(found), "", "", confirmedNoList = true)
        assertFalse(plan.relayListConfirmable)
        assertTrue(plan.relayListHeld)
        assertNull(plan.relayListTags)
    }

    @Test fun `a settled none publishes as before, with no confirm`() {
        val plan = RelayDraft.plan(edited(RelayDraft.Published(relayListKnown = true, dmListKnown = true)), "", "")
        assertNotNull(plan.relayListTags)
        assertFalse(plan.relayListConfirmable)
    }

    @Test fun `after the first list went out the next Save is an ordinary edit`() {
        val s = edited(noneAnywhere)
        val saved = RelayDraft.saved(s, RelayDraft.plan(s, "", "", confirmedNoList = true))
        assertTrue(saved.published.relayListKnown)
        assertFalse(saved.published.relayListNoneFound)
        val next = RelayDraft.plan(RelayDraft.add(saved, "wss://nos.lol", setOf(Job.READ)), "", "")
        assertFalse(next.relayListConfirmable)
        assertNotNull(next.relayListTags)
    }

    @Test fun `the confirm words`() {
        assertEquals("No relay list found anywhere. Publish this one?", com.nostrvault.ui.screens.settings.RelaysPageModel.Words.NO_LIST_CONFIRM)
    }
}
