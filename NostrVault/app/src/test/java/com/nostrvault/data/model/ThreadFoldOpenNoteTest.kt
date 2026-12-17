package com.nostrvault.data.model

import java.util.Date
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** A fold closes the open note it hides (iOS #3863). */
class ThreadFoldOpenNoteTest {
    private fun note(id: String, at: Long) = FeedNote.fromEvent(id, "alice", "hi", emptyList(), at, 1)

    private val root = note("root", 1)
    private val thread = FeedThread(
        rootId = "root",
        root = root,
        entries = listOf(FeedThreadEntry(root, 0)) + (1..5).map { FeedThreadEntry(note("r$it", 10L + it), 1) },
        latestActivity = Date(15_000),
    )

    @Test
    fun aHiddenReplyIsClosed() {
        // Folded to 3, r3..r5 (newest) show; r1 is hidden.
        assertNull(thread.openAfterFold("r1", 3))
    }

    @Test
    fun aShownReplyTheRootAndOtherThreadsStayOpen() {
        assertEquals("r5", thread.openAfterFold("r5", 3))
        assertEquals("root", thread.openAfterFold("root", 3))
        assertEquals("elsewhere", thread.openAfterFold("elsewhere", 3))
        assertNull(thread.openAfterFold(null, 3))
    }

    @Test
    fun nothingHiddenWhenTheThreadIsShort() {
        assertEquals("r1", thread.openAfterFold("r1", 5))
    }
}
