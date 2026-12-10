package com.nostrvault.service

import com.nostrvault.data.model.FeedNote

/**
 * The newest note's time in a feed list, kept for the list it was worked out
 * for. The feed's note list is replaced, never changed in place, so the same
 * list object means the same answer: a return to the app asks for it twice
 * (the absence watermark and the resume point) without scanning the feed again.
 */
internal object NewestNoteTime {
    private class Memo(val notes: List<FeedNote>, val newestMs: Long?)

    @Volatile private var memo: Memo? = null

    /** Milliseconds since 1970 of the newest note in [notes], or null when there are none. */
    fun ms(notes: List<FeedNote>): Long? {
        memo?.let { if (it.notes === notes) return it.newestMs }
        val newest = notes.maxOfOrNull { it.createdAt.time }
        memo = Memo(notes, newest)
        return newest
    }
}
