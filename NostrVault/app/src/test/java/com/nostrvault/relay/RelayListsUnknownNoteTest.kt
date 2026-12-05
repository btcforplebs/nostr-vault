package com.nostrvault.relay

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/**
 * Relays review 11-28, low note (Android): with purplepag.es or user.kindpag.es on Never connect no list is ever
 * known, and the page said only that the relays didn't answer; a lookup that threw showed an empty Yours.
 */
class RelayListsUnknownNoteTest {
    private val cached = RelayDraft.Published(read = listOf("wss://a.example.com"), write = listOf("wss://a.example.com"), relayListAt = 50)

    @Test
    fun `a settling indexer on Never connect is named in the note`() {
        val blocked = RelayListsUnknownNote.blockedIndexers { RelayMatrix.key(it) == RelayMatrix.key("wss://purplepag.es") }
        assertEquals(listOf("purplepag.es"), blocked)
        val note = RelayListsUnknownNote.text(relayListKnown = false, dmListKnown = true, blockedIndexers = blocked)!!
        assertTrue(note, note.startsWith("purplepag.es is on your Never Connect list, and your current relay list can't be checked without it."))
        assertTrue(note, note.endsWith("To publish, take it off Never Connect."))
    }

    @Test
    fun `without a block the note is as before, and none when both lists are known`() {
        assertEquals(
            "Your relays didn't send your current relay list or DM inbox. Yours shows the last copy this phone saw, " +
                "and Save keeps those changes on this device.",
            RelayListsUnknownNote.text(relayListKnown = false, dmListKnown = false, blockedIndexers = emptyList()),
        )
        assertNull(RelayListsUnknownNote.text(relayListKnown = true, dmListKnown = true, blockedIndexers = listOf("purplepag.es")))
        assertEquals(emptyList<String>(), RelayListsUnknownNote.blockedIndexers { false })
    }

    @Test
    fun `a lookup that throws shows this phone's copy, never an empty list`() = runBlocking {
        val shown = RelayListsUnknownNote.publishedOrCached({ throw IllegalStateException("boom") }, { cached })
        assertSame(cached, shown)
        assertEquals(false, shown.relayListKnown)
    }

    @Test
    fun `a cancelled lookup is not swallowed`() = runBlocking {
        try {
            RelayListsUnknownNote.publishedOrCached({ throw CancellationException("gone") }, { cached })
            fail("cancellation swallowed")
        } catch (_: CancellationException) {
        }
    }
}
