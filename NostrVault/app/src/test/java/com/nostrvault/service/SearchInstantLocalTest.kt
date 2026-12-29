package com.nostrvault.service

import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.GlobalSearchResults
import com.nostrvault.data.model.PeopleSearchRank
import com.nostrvault.data.model.SearchTermMatcher
import com.nostrvault.util.SearchFold
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The pass that runs on every key: saved people and notes, in memory (search audit finding 6). iOS: SearchInstantLocalTests. */
class SearchInstantLocalTest {
    private fun hex(i: Int) = "%064x".format(i)
    private fun person(i: Int, name: String, about: String? = null) = FeedProfile(pubkey = hex(i), name = name, about = about)
    private fun note(i: Int, text: String, by: Int = 900, at: Long = i.toLong(), tags: List<List<String>> = emptyList(), kind: Int = 1) =
        FeedNote.fromEvent(hex(100_000 + i), hex(by), text, tags, at, kind)

    private fun run(
        q: String, people: List<FeedProfile> = emptyList(), notes: List<FeedNote> = emptyList(),
        own: Set<String> = emptySet(), cancelled: Boolean = false,
    ) = SearchInstantLocal.match(
        q, SearchTermMatcher.create(q)!!, people, notes, PeopleSearchRank.Circle(own, emptySet(), emptySet()),
        skipAuthors = own, isCancelled = { cancelled },
    )

    @Test fun savedPeopleMatchWithoutTheirAccents() {
        val people = listOf(person(1, "Zoë"), person(2, "José Ñandú"), person(3, "Bob"))
        assertEquals(listOf("Zoë"), run("zoe", people).profiles.map { it.name })
        assertEquals(listOf("José Ñandú"), run("nandu jose", people).profiles.map { it.name })
        assertEquals("an accent typed finds the plain name too", listOf("Bob"), run("bób", people).profiles.map { it.name })
    }

    @Test fun notesMatchWithoutAccentsAndNewestFirst() {
        val notes = listOf(note(1, "Um café"), note(2, "long read", tags = listOf(listOf("title", "Cafe notes"))), note(3, "tea"))
        assertEquals(listOf(notes[1].id, notes[0].id), run("cafe", notes = notes).notes.map { it.id })
    }

    @Test fun lettersThatOnlyLookAccentedStayApart() {
        assertEquals("sao paulo", SearchFold.fold("São Paulo"))
        assertEquals("i", SearchFold.fold("İ"))
        assertFalse(SearchFold.fold("が") == SearchFold.fold("か"))
        assertFalse(SearchFold.fold("각").contains(SearchFold.fold("가")))
    }

    @Test fun yourOwnNotesAreLeftOutBeforeTheCut() {
        val mine = (1..SearchInstantLocal.MAX_NOTES + 50).map { note(it, "garden", by = 7, at = 10_000L + it) }
        val theirs = note(5_000, "garden", at = 1)
        assertEquals(listOf(theirs.id), run("garden", notes = mine + theirs, own = setOf(hex(7))).notes.map { it.id })
    }

    @Test fun aNewerKeyStopsIt() {
        val people = (1..2_000).map { person(it, "sam$it") }
        assertTrue(run("sam", people, cancelled = true).isEmpty)
        assertEquals(SearchInstantLocal.MAX_PROFILES, run("sam", people).profiles.size)
    }

    @Test fun whatStreamsInWinsAndTheRestIsAdded() {
        val newer = person(1, "Ann B")
        val out = SearchInstantLocal.union(
            GlobalSearchResults(listOf(newer), listOf(note(1, "x"))),
            GlobalSearchResults(listOf(person(1, "Ann"), person(2, "Bo")), listOf(note(1, "x"), note(2, "x"))),
        )
        assertEquals(listOf("Ann B", "Bo"), out.profiles.map { it.name })
        assertEquals(listOf(note(1, "x").id, note(2, "x").id), out.notes.map { it.id })
    }
}
