package com.nostrvault.relay

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Two Saves in a row: the index relays get each list, and a copy older than the last Save never wins a lookup. */
class RelayListIndexRelaysTest {
    private val purple = "wss://purplepag.es"
    private val kind = "wss://user.kindpag.es"

    @Test fun `a saved list goes to both index relays, never to one on Never connect`() {
        assertEquals(listOf(purple, kind), RelayDraft.indexTargets(emptyList()))
        assertEquals(listOf(kind), RelayDraft.indexTargets(listOf("wss://PurplePag.es/")))
        assertEquals(emptyList<String>(), RelayDraft.indexTargets(listOf(purple, kind)))
    }

    @Test fun `Save refuses a copy older than this phone's last Save, or none`() {
        assertTrue(RelayDraft.staleAtSave(openedWithList = true, openedAt = 100, foundAt = 150, lastSaveAt = 200))
        assertTrue(RelayDraft.staleAtSave(openedWithList = true, openedAt = null, foundAt = 150, lastSaveAt = 200))
        assertTrue(RelayDraft.staleAtSave(openedWithList = false, openedAt = null, foundAt = null, lastSaveAt = 200))
        assertFalse(RelayDraft.staleAtSave(openedWithList = true, openedAt = 100, foundAt = 200, lastSaveAt = 200))
        // The check from before is as strict as it was, with or without a last Save.
        assertTrue(RelayDraft.staleAtSave(openedWithList = true, openedAt = 300, foundAt = 250, lastSaveAt = 200))
        assertTrue(RelayDraft.staleAtSave(openedWithList = true, openedAt = 300, foundAt = 250))
        assertTrue(RelayDraft.staleAtSave(openedWithList = true, openedAt = null, foundAt = null))
    }

    @Test fun `both index relays answering with the older copy don't end the lookup`() {
        val both = listOf(purple, kind)
        assertFalse(RelayDraft.canEndEarly(RelayDraft.hasLastSave(150, 200), both))
        assertTrue(RelayDraft.canEndEarly(RelayDraft.hasLastSave(200, 200), both))
        assertTrue("no Save here yet: as before", RelayDraft.canEndEarly(RelayDraft.hasLastSave(150, null), both))
    }

    @Test fun `the lookup and both Saves use the last Save`() {
        fun src(path: String) = File("src/main/java/com/nostrvault/service/nostr/$path").readText()
        assertTrue("notBefore = com.nostrvault.relay.RelayLastSave.shared.signedAt(owner," in src("FirstRelayListPublish.kt"))
        val look = src("NostrServiceLookups.kt").substringAfter("fun NostrService.lookupNewestReplaceableImpl")
        assertEquals("the grace and the early end", 2, Regex("hasLastSave\\([a-z.]+createdAt, notBefore\\)").findAll(look).count())
        val pub = src("NostrServiceListPublishing.kt")
        for (list in listOf("RELAYS", "DMS")) {
            assertTrue(list, "RelayLastSave.shared.signedAt(owner, ListKind.$list))" in pub)
            assertTrue(list, "{ postSavedRelayList(it, ListKind.$list) }" in pub)
        }
    }
}
