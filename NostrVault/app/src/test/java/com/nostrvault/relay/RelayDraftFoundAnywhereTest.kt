package com.nostrvault.relay

import com.nostrvault.relay.RelayMatrix.Job
import com.nostrvault.ui.screens.settings.RelaysPageModel
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Logen 98fe1822 (2026-12-16): a relay list found on any relay counts as known, the newest found winning, with no wait
 * for silent indexers; the DM inbox list (10050) gets the same rule and the same "none found anywhere" confirm; the
 * empty-list Fix leads to that confirm instead of stopping on "unchecked".
 */
class RelayDraftFoundAnywhereTest {

    private val damus = "wss://relay.damus.io"
    private val land = "wss://nostr.land"
    private val purple = "wss://purplepag.es"
    private val kind = "wss://user.kindpag.es"
    private val primal = "wss://relay.primal.net"
    private val lists = RelayMatrix.Lists(read = listOf(damus), write = listOf(damus), dms = listOf(damus), search = emptyList(), import = emptyList())

    private fun addDms(published: RelayDraft.Published) =
        RelayDraft.add(RelayDraft.start(lists, published), land, setOf(Job.DMS))

    @Test fun `a copy found on any relay is known, with no indexer answering`() {
        assertTrue(RelayDraft.known(found = true, answeredBy = listOf(primal)))
        assertTrue(RelayDraft.known(found = true, answeredBy = emptyList()))
    }

    @Test fun `none found is known only when both indexers answered, and a copy dated ahead never is`() {
        assertFalse(RelayDraft.known(found = false, answeredBy = listOf(purple, primal)))
        assertTrue(RelayDraft.known(found = false, answeredBy = listOf(purple, kind)))
        assertFalse(RelayDraft.known(found = true, answeredBy = listOf(purple, kind), ahead = true))
    }

    @Test fun `Save signs onto a copy found anywhere, or a confirmed first list while still none is found`() {
        assertTrue(RelayDraft.saveMaySign(found = true, answeredBy = listOf(damus), ahead = false, confirmedNoList = false))
        assertFalse(RelayDraft.saveMaySign(found = false, answeredBy = listOf(purple), ahead = false, confirmedNoList = false))
        assertTrue(RelayDraft.saveMaySign(found = false, answeredBy = listOf(purple), ahead = false, confirmedNoList = true))
        // Offline, or only big relays answering: nothing was searched where lists live, even confirmed.
        assertFalse(RelayDraft.saveMaySign(found = false, answeredBy = listOf(primal), ahead = false, confirmedNoList = true))
        assertFalse(RelayDraft.saveMaySign(found = false, answeredBy = listOf(purple, kind), ahead = true, confirmedNoList = true))
    }

    @Test fun `a found copy ends the lookup after a short grace, not the full wait`() {
        assertTrue(RelayDraft.FOUND_GRACE_MS in 1..2_000)
        assertTrue(RelayDraft.FOUND_GRACE_MS < RelayDraft.LIST_LOOKUP_TIMEOUT_MS)
    }

    @Test fun `a DM inbox list found nowhere asks once instead of holding silently`() {
        val plan = RelayDraft.plan(addDms(RelayDraft.Published(relayListKnown = true, dmListNoneFound = true)), "", "")
        assertTrue(plan.dmListConfirmable)
        assertTrue(plan.confirmable)
        assertTrue(plan.dmListHeld)
        assertNull(plan.dmRelays)
        assertEquals("No DM inbox list found anywhere. Publish this one?", RelaysPageModel.Words.noListConfirm(plan))
    }

    @Test fun `after the confirm the first DM inbox list is published, and the next Save is ordinary`() {
        val s = addDms(RelayDraft.Published(relayListKnown = true, dmListNoneFound = true))
        val plan = RelayDraft.plan(s, "", "", confirmedNoList = true)
        assertTrue(plan.dmRelays!!.any { RelayMatrix.key(it) == RelayMatrix.key(land) })
        assertFalse(plan.dmListHeld)
        val saved = RelayDraft.saved(s, plan)
        assertTrue(saved.published.dmListKnown)
        assertFalse(saved.published.dmListNoneFound)
        val next = RelayDraft.plan(RelayDraft.add(saved, "wss://nos.lol", setOf(Job.DMS)), "", "")
        assertFalse(next.confirmable)
        assertNotNull(next.dmRelays)
    }

    @Test fun `a DM inbox list not found and not confirmed nowhere keeps today's hold, even confirmed`() {
        val plan = RelayDraft.plan(addDms(RelayDraft.Published(relayListKnown = true)), "", "", confirmedNoList = true)
        assertFalse(plan.dmListConfirmable)
        assertTrue(plan.dmListHeld)
        assertNull(plan.dmRelays)
    }

    @Test fun `both lists found nowhere take one question`() {
        val start = RelayDraft.start(lists, RelayDraft.Published(relayListNoneFound = true, dmListNoneFound = true))
        val plan = RelayDraft.plan(RelayDraft.add(start, land, setOf(Job.READ, Job.WRITE, Job.DMS)), "", "")
        assertTrue(plan.relayListConfirmable && plan.dmListConfirmable)
        assertEquals("No relay list or DM inbox list found anywhere. Publish these?", RelaysPageModel.Words.noListConfirm(plan))
    }

    @Test fun `lists found nowhere are checked, so the health line offers the Fix, and the Fix is not stopped`() {
        val start = RelayDraft.start(lists.copy(write = emptyList()), RelayDraft.Published(relayListNoneFound = true, dmListNoneFound = true))
        assertFalse(RelaysPageModel.unchecked(start))
        assertTrue(RelaysPageModel.unchecked(RelayDraft.start(lists, RelayDraft.Published())))
        val (next, added) = RelaysPageModel.addRecommended(start, RelaysPageModel.Fix.ALL)
        assertTrue(added.isNotEmpty())
        val plan = RelayDraft.plan(next, "", "")
        assertTrue(plan.relayListConfirmable)
        assertNull(RelaysPageModel.fixProblem(next, plan))
        assertNotNull(RelayDraft.plan(next, "", "", confirmedNoList = true).relayListTags)
    }

    @Test fun `the lookups and Saves use the found-anywhere rule`() {
        val pub = java.io.File("src/main/java/com/nostrvault/service/nostr/NostrServiceListPublishing.kt").readText()
        val look = pub.substringAfter("fun NostrService.lookupRelayListsImpl").substringBefore("\n    }\n")
        assertTrue("relayListKnown = rl != null && com.nostrvault.relay.RelayDraft.known(" in look)
        assertTrue("val dmKnown = dl != null && com.nostrvault.relay.RelayDraft.known(" in look)
        assertTrue("dmListNoneFound = dl != null && com.nostrvault.relay.RelayDraft.noneFound(" in look)
        assertEquals(2, Regex("lookupOwnListImpl\\(100(02|50)").findAll(look).count())
        for (fn in listOf("fun NostrService.publishOwnerRelayListTagsImpl", "fun NostrService.publishDMRelayList")) {
            val body = pub.substringAfter(fn).substringBefore("\n    }\n")
            assertTrue("$fn must sign by saveMaySign", "RelayDraft.saveMaySign(" in body && "lookupOwnListImpl(" in body)
            assertFalse("$fn must not need both indexers", "RelayDraft.settled(" in body)
        }
        val vault = java.io.File("src/main/java/com/nostrvault/service/nostr/DesktopVaultListEdit.kt").readText()
        assertTrue("RelayDraft.known(lookup.event != null" in vault && "RelayDraft.settled(" !in vault)
        val first = java.io.File("src/main/java/com/nostrvault/service/nostr/FirstRelayListPublish.kt").readText()
        assertTrue("graceAfterFoundMs = com.nostrvault.relay.RelayDraft.FOUND_GRACE_MS" in first)
        val screen = java.io.File("src/main/java/com/nostrvault/ui/screens/settings/RelaysSimpleScreen.kt").readText()
        assertTrue("viewModel.fixAndPublish(next, confirmedNoList = firstPlan.confirmable)" in screen)
    }
}
