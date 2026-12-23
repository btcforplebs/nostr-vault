package com.nostrvault.relay

import com.nostrvault.relay.RelayMatrix.Job
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/** The Relays page after its own Save was refused by the signer (iOS #4021). */
class RelaySaveTrailTest {
    private val damus = "wss://relay.damus.io"
    private val primal = "wss://relay.primal.net"
    private val land = "wss://nostr.land"
    private val published = RelayDraft.Published(
        read = listOf(damus), write = listOf(damus), dms = listOf(damus),
        relayListKnown = true, dmListKnown = true, relayListAt = 1_000, dmListAt = 1_000,
    )
    private val opened = RelayDraft.start(RelayMatrix.Lists(listOf(damus), listOf(damus), listOf(damus), emptyList(), emptyList()), published)

    private fun save(state: RelayDraft.State) = RelayDraft.saved(state, RelayDraft.plan(state, "", ""))

    @Test fun `after a refusal the next Save carries both edits and is not refused as older`() {
        val saved = save(RelayDraft.add(opened, primal, setOf(Job.READ, Job.WRITE)))
        assertTrue("the bug: the real copy looks older", RelayDraft.staleAtSave(true, saved.published.relayListAt, 1_000))

        val back = RelaySaveTrail.relayListRefused(saved, saved.published, published)
        assertFalse(RelayDraft.staleAtSave(true, back.published.relayListAt, 1_000))
        val plan = RelayDraft.plan(RelayDraft.add(back, land, setOf(Job.READ, Job.WRITE)), "", "")
        val next = RelayDraft.rebaseRelayList(back.published.relayListBefore, plan.relayListTags!!, listOf(listOf("r", damus)))
        assertEquals(setOf(damus, primal, land).map(RelayMatrix::key).toSet(), next.map { RelayMatrix.key(it[1]) }.toSet())
    }

    @Test fun `the DM inbox goes back too, each list on its own`() {
        val saved = save(RelayDraft.add(opened, primal, setOf(Job.READ, Job.WRITE, Job.DMS)))
        val back = RelaySaveTrail.dmListRefused(saved, saved.published, published)
        assertEquals(published.dms, back.published.dms)
        assertEquals(1_000L, back.published.dmListAt)
        assertEquals("the relay list was signed", saved.published.relayListAt, back.published.relayListAt)
        assertEquals(saved.published.read, back.published.read)
    }

    @Test fun `lists looked up again since are left alone`() {
        val saved = save(RelayDraft.add(opened, primal, setOf(Job.READ, Job.WRITE, Job.DMS)))
        val looked = opened.copy(published = published.copy(read = listOf(land), relayListAt = 2_000, dmListAt = 2_000))
        assertSame(looked, RelaySaveTrail.relayListRefused(looked, saved.published, published))
        assertSame(looked, RelaySaveTrail.dmListRefused(looked, saved.published, published))
    }
}
