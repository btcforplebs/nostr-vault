package com.nostrvault.ui.screens

import com.nostrvault.data.model.FeedNote
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** First-run report 2026-12-03 break 1-2: one follow buried every other candidate. */
class FillYourFeedRowsTest {
    private fun note(id: String, pubkey: String, at: Long) = FeedNote.fromEvent(
        id = id, pubkey = pubkey, content = "post $id", tags = emptyList(), createdAt = at, kind = 1,
    )

    @Test
    fun fillingOnlyWhileScreenedAndShortOfFive() {
        assertTrue(FillYourFeedRows.filling(screened = true, followCount = 0))
        assertTrue(FillYourFeedRows.filling(screened = true, followCount = 4))
        assertFalse(FillYourFeedRows.filling(screened = true, followCount = 5))
        assertFalse(FillYourFeedRows.filling(screened = false, followCount = 1))
    }

    @Test
    fun aFollowKeepsOnlyTheirNewestTwoWhileFilling() {
        var list: List<FeedNote> = emptyList()
        // Jordan's backlog arriving newest-first, as the relay streams it: 7 posts filled the screen.
        for (i in 7 downTo 1) {
            list = FillYourFeedRows.insert(list, note("j$i", "jordan", 1_000L + i), filling = true, maxNotes = 1500) ?: list
        }
        assertEquals(listOf("j7", "j6"), list.map { it.id })
    }

    @Test
    fun aNewerPostReplacesTheOldestOfTheTwo() {
        var list = listOf(note("j2", "jordan", 200), note("j1", "jordan", 100))
        list = FillYourFeedRows.insert(list, note("j3", "jordan", 300), filling = true, maxNotes = 1500)!!
        assertEquals(listOf("j3", "j2"), list.map { it.id })
    }

    @Test
    fun theOneLeftOutComesBackNull() {
        val list = listOf(note("j2", "jordan", 200), note("j1", "jordan", 100))
        assertNull(FillYourFeedRows.insert(list, note("j0", "jordan", 50), filling = true, maxNotes = 1500))
    }

    @Test
    fun theCapIsPerPerson() {
        var list: List<FeedNote> = emptyList()
        listOf(note("a1", "a", 10), note("a2", "a", 20), note("b1", "b", 15), note("b2", "b", 25), note("a3", "a", 30))
            .forEach { list = FillYourFeedRows.insert(list, it, filling = true, maxNotes = 1500) ?: list }
        assertEquals(listOf("a3", "b2", "a2", "b1"), list.map { it.id })
    }

    @Test
    fun noCapOnceTheFeedIsFull() {
        var list: List<FeedNote> = emptyList()
        for (i in 1..5) list = FillYourFeedRows.insert(list, note("j$i", "jordan", i.toLong()), filling = false, maxNotes = 1500)!!
        assertEquals(5, list.size)
        assertEquals("j5", list.first().id)
    }

    @Test
    fun maxNotesStillTrimsTheOldest() {
        var list: List<FeedNote> = emptyList()
        for (i in 1..4) list = FillYourFeedRows.insert(list, note("n$i", "p$i", i.toLong()), filling = false, maxNotes = 3)!!
        assertEquals(listOf("n4", "n3", "n2"), list.map { it.id })
    }

    @Test
    fun strangersLeadOnlyWhenScreened() {
        assertTrue(FillYourFeedRows.strangersFirst(screened = true))
        assertFalse(FillYourFeedRows.strangersFirst(screened = false))
    }

    @Test
    fun screenedACardWithAStrangerStaysWithTheStrangers() {
        val mixed = listOf("s1", "f1")
        val followsOnly = listOf("root", "f2")
        val strangersOnly = listOf("s2")
        val (top, rest) = FillYourFeedRows.partitionThreads(
            listOf(mixed, followsOnly, strangersOnly), { it },
            followIds = setOf("f1", "f2"), strangerIds = setOf("s1", "s2"), screened = true,
        )
        assertEquals(listOf(followsOnly), top)
        assertEquals(listOf(mixed, strangersOnly), rest)
    }

    // NU11: someone followed after their posts came in moved below the strangers on iPhone only.
    @Test
    fun screenedAJustFollowedPersonsRowsMoveBelowTheStrangers() {
        val follows = listOf(note("f1", "friend", 50))
        val others = listOf(note("s1", "stranger", 40), note("j1", "jordan", 30), note("s2", "stranger2", 20))
        val (top, rest) = FillYourFeedRows.split(follows, others, setOf("friend", "JORDAN"), screened = true, filling = false)
        assertEquals(listOf("f1", "j1"), top.map { it.id })
        assertEquals(listOf("s1", "s2"), rest.map { it.id })
    }

    @Test
    fun fillingTheMovedRowsKeepTheTwoPostCap() {
        val follows = listOf(note("j1", "jordan", 50), note("j2", "jordan", 40))
        val others = listOf(note("j3", "jordan", 30), note("s1", "stranger", 20))
        val (top, rest) = FillYourFeedRows.split(follows, others, setOf("jordan"), screened = true, filling = true)
        assertEquals(listOf("j1", "j2"), top.map { it.id })
        assertEquals(listOf("s1"), rest.map { it.id })
    }

    @Test
    fun underTheWebOfTrustTheGroupsAreDrawnAsTheyAre() {
        val others = listOf(note("j1", "jordan", 30))
        val (top, rest) = FillYourFeedRows.split(emptyList(), others, setOf("jordan"), screened = false, filling = false)
        assertTrue(top.isEmpty())
        assertEquals(listOf("j1"), rest.map { it.id })
    }

    @Test
    fun aMovedRowGetsANewKey() {
        assertTrue(FillYourFeedRows.followsKey("j1") != "j1")
    }

    @Test
    fun underTheWebOfTrustAnyFollowLiftsTheCard() {
        val mixed = listOf("s1", "f1")
        val (top, rest) = FillYourFeedRows.partitionThreads(
            listOf(mixed, listOf("s2")), { it },
            followIds = setOf("f1"), strangerIds = setOf("s1", "s2"), screened = false,
        )
        assertEquals(listOf(mixed), top)
        assertEquals(listOf(listOf("s2")), rest)
    }
}
