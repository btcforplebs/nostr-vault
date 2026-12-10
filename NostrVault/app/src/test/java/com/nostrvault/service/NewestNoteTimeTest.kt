package com.nostrvault.service

import com.nostrvault.data.model.FeedNote
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.util.Date

class NewestNoteTimeTest {

    private fun note(id: String, ms: Long) = FeedNote(
        id = id, pubkey = "alice", content = "", createdAt = Date(ms), tags = emptyList(), kind = 1,
        repostedBy = null, isReply = false, replyToPubkey = null, parentEventId = null,
        mediaURLs = emptyList(), linkURLs = emptyList(), quotedEventIds = emptyList(), repostedEventId = null,
    )

    @Test
    fun newestOfTheList() {
        assertEquals(3_000L, NewestNoteTime.ms(listOf(note("a", 1_000), note("b", 3_000), note("c", 2_000))))
    }

    @Test
    fun emptyIsNull() {
        assertNull(NewestNoteTime.ms(emptyList()))
    }

    @Test
    fun aNewListIsWorkedOutAgain() {
        assertEquals(1_000L, NewestNoteTime.ms(listOf(note("a", 1_000))))
        assertEquals(5_000L, NewestNoteTime.ms(listOf(note("a", 1_000), note("b", 5_000))))
    }

    @Test
    fun theSameListIsNotScannedAgain() {
        // The feed swaps whole lists; a list changed in place is how a cache hit shows.
        val notes = mutableListOf(note("a", 1_000))
        assertEquals(1_000L, NewestNoteTime.ms(notes))
        notes += note("b", 9_000)
        assertEquals(1_000L, NewestNoteTime.ms(notes))
    }
}
