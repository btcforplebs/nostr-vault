package com.nostrvault.relay

import com.nostrvault.relay.RelayMatrix.Job
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class RelaysSimpleTest {
    private fun state(read: List<String>, write: List<String>, dms: List<String>): RelayDraft.State {
        val lists = RelayMatrix.Lists(read, write, dms, emptyList(), emptyList())
        val published = RelayDraft.Published(read = read, write = write, dms = dms, relayListKnown = true, dmListKnown = true)
        return RelayDraft.start(lists, published, emptyList(), RelayDraft.DeviceStamps())
    }

    @Test
    fun publicSwitchIsMyPostsAndMentionsTogether() {
        var s = state(listOf("wss://a.example"), listOf("wss://a.example"), listOf("wss://a.example"))
        val key = RelayMatrix.key("wss://a.example")
        assertTrue(RelaysSimple.isPublicOn(RelaysSimple.rows(s).single()))
        s = RelaysSimple.settingPublic(s, key, false)
        val row = RelaysSimple.rows(s).single()
        assertFalse(row.has(Job.READ) || row.has(Job.WRITE))
        assertTrue("Messages untouched", row.has(Job.DMS))
    }

    @Test
    fun recommendedTurnsOthersOffAndKeepsTheirRows() {
        val s = RelaysSimple.usingRecommended(state(listOf("wss://a.example"), listOf("wss://a.example"), listOf("wss://a.example")))
        val rows = RelaysSimple.rows(s).associateBy { it.entry.key }
        assertEquals(emptySet<Job>(), rows.getValue(RelayMatrix.key("wss://a.example")).jobs)
        for (url in RelayMatrix.recommendedRelays) {
            assertEquals(setOf(Job.READ, Job.WRITE, Job.DMS), rows.getValue(RelayMatrix.key(url)).jobs)
        }
    }

    @Test
    fun nothingPublishedWarnsAndRecommendedFixesIt() {
        // No published list: the starter relays are device-only rows.
        val lists = RelayMatrix.Lists(RelayMatrix.recommendedRelays, RelayMatrix.recommendedRelays, RelayMatrix.recommendedRelays, listOf("wss://s.example"), emptyList())
        val s = RelayDraft.start(lists, RelayDraft.Published(relayListKnown = true, dmListKnown = true), emptyList(), RelayDraft.DeviceStamps())
        assertTrue(RelaysSimple.rows(s).isEmpty())
        assertEquals(
            listOf(RelayMatrix.Problem.NoWrite, RelayMatrix.Problem.NoRead, RelayMatrix.Problem.NoDMs),
            RelayMatrix.problems(RelaysSimple.publishedLists(s), "", emptyList()),
        )
        val fixed = RelaysSimple.usingRecommended(s)
        assertEquals(2, RelaysSimple.rows(fixed).size)
        assertEquals(emptyList<RelayMatrix.Problem>(), RelayMatrix.problems(RelaysSimple.publishedLists(fixed), "", emptyList()))
    }

    @Test
    fun addRefusesAddressesOthersCantReach() {
        assertEquals(RelaysSimple.Added.Ok("wss://relay.example.com"), RelaysSimple.parse("relay.example.com"))
        assertEquals(RelaysSimple.Added.NotPublic, RelaysSimple.parse("ws://192.168.1.4:4848"))
        assertEquals(RelaysSimple.Added.Invalid, RelaysSimple.parse("not a relay"))
    }

    @Test
    fun recommendedIsPrimalAndBtcforplebsNeverDamusOrNosLol() {
        assertEquals(listOf("wss://relay.primal.net", "wss://relay.btcforplebs.com"), RelayMatrix.recommendedRelays)
        val fresh = HavenConfig.newInstall()
        assertEquals(RelayMatrix.recommendedRelays, fresh.blastrRelays)
        assertEquals(RelayMatrix.recommendedRelays, fresh.dmRelays)
        assertEquals(RelayMatrix.recommendedRelays, fresh.feedRelays)
    }
}
