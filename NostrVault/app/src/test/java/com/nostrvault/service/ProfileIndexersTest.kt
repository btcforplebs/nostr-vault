package com.nostrvault.service

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * A kind 0 goes to every profile indexer beyond the relays it already goes
 * to, and the newest one is read back from them (2026-12-15: a lud16 change
 * reached purplepag.es but not relay.primal.net, and the editor showed the old).
 */
class ProfileIndexersTest {
    @Test
    fun profileGoesToEveryIndexerAndIsReadFromThemNewestWins() {
        val plan = listOf("wss://relay.example.com", "wss://relay.primal.net/")
        assertEquals(listOf("wss://purplepag.es"), ProfileIndexers.extraTargets(0, plan))
        assertEquals(ProfileIndexers.RELAYS, ProfileIndexers.extraTargets(0, emptyList()))
        for (kind in listOf(1, 3, 10002)) assertEquals(emptyList<String>(), ProfileIndexers.extraTargets(kind, plan))

        val lookup = ProfileIndexers.lookupRelays(listOf("wss://relay.example.com", "wss://purplepag.es/"))
        assertEquals("wss://relay.example.com", lookup.first())
        assertEquals(listOf("wss://relay.example.com", "wss://purplepag.es/", "wss://relay.primal.net"), lookup)

        assertTrue(ProfileIndexers.isNewer(1_797_340_320, 1_797_338_700)) // 13:12Z beats the 12:45Z copy held
        assertFalse(ProfileIndexers.isNewer(1_797_338_700, 1_797_340_320)) // an older copy never replaces it
        assertTrue(ProfileIndexers.isNewer(1, null))
    }

    @Test
    fun someoneElsesProfileIsAskedOfTheirOwnWriteRelaysFirst() {
        val write = (1..8).map { "wss://w$it.example" }
        val ask = ProfileIndexers.authorLookupRelays(write, listOf("wss://mine.example", "wss://relay.primal.net/", "wss://b", "wss://c", "wss://d"))
        // Their first 6 write relays, both indexers, then 3 of ours (primal only once).
        assertEquals(write.take(6) + ProfileIndexers.RELAYS + listOf("wss://mine.example", "wss://b"), ask)
        // No relay list known: the indexers still answer.
        assertEquals(ProfileIndexers.RELAYS, ProfileIndexers.authorLookupRelays(emptyList(), emptyList()))
    }

    @Test
    fun relayListGoesOnlyToIndexersThatLackIt() {
        assertEquals(listOf("wss://relay.primal.net"), ProfileIndexers.missingFrom(setOf("wss://purplepag.es/", "wss://x")))
        assertEquals(ProfileIndexers.RELAYS, ProfileIndexers.missingFrom(emptySet()))
        assertEquals(emptyList<String>(), ProfileIndexers.missingFrom(ProfileIndexers.RELAYS))
    }

    @Test
    fun relayRowsListWriteRelaysFirstAndMarkBothJobs() {
        val rows = ProfileIndexers.relayRows(
            read = listOf("wss://inbox.example", "wss://both.example/"),
            write = listOf("wss://both.example", "wss://out.example"),
        )
        assertEquals(
            listOf(
                ProfileIndexers.RelayRow("wss://both.example", write = true, read = true),
                ProfileIndexers.RelayRow("wss://out.example", write = true, read = false),
                ProfileIndexers.RelayRow("wss://inbox.example", write = false, read = true),
            ),
            rows,
        )
        assertEquals("Posts · Mentions", com.nostrvault.ui.screens.profile.relayJob(rows[0]))
        assertEquals("Posts", com.nostrvault.ui.screens.profile.relayJob(rows[1]))
        assertEquals("Mentions", com.nostrvault.ui.screens.profile.relayJob(rows[2]))
    }

    @Test
    fun saveSaysWhereItLandedAndWarnsBelowTwo() {
        val both = ProfileIndexers.reach(listOf("wss://own.example", "wss://purplepag.es", "wss://relay.primal.net/"))
        assertEquals("Saved to 3 relays, including purplepag.es and Primal", both.message)
        assertFalse(both.thin)
        val one = ProfileIndexers.reach(listOf("wss://own.example", "wss://purplepag.es"))
        assertEquals("Saved to 2 relays, including purplepag.es", one.message)
        assertFalse(one.thin)
        assertEquals("Saved to 2 relays", ProfileIndexers.reach(listOf("wss://a", "wss://b")).message)
        val thin = ProfileIndexers.reach(listOf("wss://own.example"))
        assertTrue(thin.thin)
        assertEquals("Saved to only 1 relay. Others may still see your old profile.", thin.message)
        // The same relay answering twice counts once.
        assertTrue(ProfileIndexers.reach(listOf("wss://own.example", "wss://own.example/")).thin)
    }
}
