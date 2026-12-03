package com.nostrvault.service

import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.GlobalSearchResults
import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Test

/** The WoT page's search leaves out notes by any account on the device; profiles stay. */
class SearchOwnNotesFilterTest {

    private val active = "a".repeat(64)
    private val secondAccount = "c".repeat(64)
    private val stranger = "f".repeat(64)
    private val own = setOf(active, secondAccount)

    private fun note(id: String, pubkey: String) =
        FeedNote.fromEvent(id, pubkey, "Sunset at the pier", emptyList(), 1_700_000_000L, 1, null)

    private val results = GlobalSearchResults(
        profiles = listOf(FeedProfile(pubkey = active), FeedProfile(pubkey = stranger)),
        notes = listOf(
            note("1".repeat(64), active),
            note("2".repeat(64), secondAccount),
            note("3".repeat(64), stranger),
        ),
    )

    @Test fun `notes by every signed-in account are dropped, a stranger's stays`() {
        val out = SearchOwnNotesFilter.apply(results, own)
        assertEquals(listOf("3".repeat(64)), out.notes.map { it.id })
    }

    @Test fun `own profiles stay in Users`() {
        val out = SearchOwnNotesFilter.apply(results, own)
        assertEquals(listOf(active, stranger), out.profiles.map { it.pubkey })
    }

    @Test fun `an uppercase author key still matches`() {
        val out = SearchOwnNotesFilter.apply(
            GlobalSearchResults(notes = listOf(note("4".repeat(64), "C".repeat(64)))), own)
        assertEquals(emptyList<String>(), out.notes.map { it.id })
    }

    @Test fun `no accounts on the device changes nothing`() {
        assertSame(results, SearchOwnNotesFilter.apply(results, emptySet()))
    }
}
