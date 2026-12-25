package com.nostrvault.data.model

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** People come before the notes only when their name matches (search audit finding 13). */
class SearchResultsOrderTest {
    private fun key(c: Char) = c.toString().repeat(64)
    private fun note(id: Char, by: String) = FeedNote.fromEvent(key(id), by, "my garden", emptyList(), 1_700_000_000L, 1, null)

    private val rose = FeedProfile(pubkey = key('1'), name = "Rose Garden")
    private val fay = FeedProfile(pubkey = key('2'), name = "Fay", about = "I love my garden")
    private val nip = FeedProfile(pubkey = key('3'), name = "Pat", nip05 = "pat@garden.example")
    private val unseen = FeedProfile(pubkey = key('4'), name = "Quinn")
    private val stranger = FeedProfile(pubkey = key('5'), name = "Zed", about = "garden gnomes")
    private val circle = PeopleSearchRank.Circle(
        own = emptySet(), follows = setOf(rose, fay, nip, unseen).map { it.pubkey }.toSet(), web = emptySet(),
    )

    @Test fun onlyNameMatchesComeBeforeTheNotes() {
        val split = SearchResultsOrder.apply(
            GlobalSearchResults(listOf(fay, unseen, stranger, nip, rose), listOf(note('a', fay.pubkey), note('b', stranger.pubkey))),
            "garden", circle,
        )
        assertEquals(setOf(rose.pubkey, nip.pubkey), split.inside.profiles.map { it.pubkey }.toSet())
        // Still findable, below: by bio, then whoever only a server could match.
        assertEquals(listOf(fay.pubkey, unseen.pubkey), split.inside.bioProfiles.map { it.pubkey })
        assertEquals(1, split.inside.notes.size)
        assertEquals(emptyList<String>(), split.outside.profiles.map { it.pubkey })
        assertEquals(listOf(stranger.pubkey), split.outside.bioProfiles.map { it.pubkey })
        assertEquals("the fold counts them too", 2, split.outsideCount)
    }

    @Test fun aNameMatchesInAnyWordOrderAndWithoutAccents() {
        val brook = PeopleSearchRank.Person(key('6'), displayName = "Brook Alma", about = "potter")
        assertTrue(PeopleSearchRank.matchesName("alma brook", brook))
        assertTrue(PeopleSearchRank.matchesName("ALM", brook))
        assertFalse("one word from the name, one from the bio", PeopleSearchRank.matchesName("alma potter", brook))
        assertTrue(PeopleSearchRank.matchesName("zoe", PeopleSearchRank.Person(key('7'), name = "Zoë")))
        assertFalse(PeopleSearchRank.matchesName("  ", brook))
    }

    @Test fun aResultWithOnlyBioMatchesIsNotEmpty() {
        assertTrue(GlobalSearchResults().isEmpty)
        assertFalse(GlobalSearchResults(bioProfiles = listOf(fay)).isEmpty)
    }
}
