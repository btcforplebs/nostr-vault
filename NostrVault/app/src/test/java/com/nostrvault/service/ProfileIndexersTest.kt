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
}
