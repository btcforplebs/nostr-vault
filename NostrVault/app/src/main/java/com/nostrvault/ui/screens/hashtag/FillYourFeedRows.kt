package com.nostrvault.ui.screens

import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.WotUnlock

/**
 * How the topic feed lays out while a new account fills its feed (the
 * meter is up, under [WotUnlock.MIN_FOLLOWS] follows). The first follow used
 * to fill the screen with that one person's posts and push every other
 * candidate out of view, with no Skip (first-run report 2026-12-03, Logen's
 * go ee12548d): strangers stay on top, the people you already follow get at
 * most [PER_FOLLOW] posts each, drawn below them, and nobody's older posts
 * are fetched by name.
 */
object FillYourFeedRows {
    /** Posts each followed person keeps in the follows group while filling. */
    const val PER_FOLLOW = 2

    /** Still finding the first 5: screened and short of the unlock. */
    fun filling(screened: Boolean, followCount: Int): Boolean =
        screened && WotUnlock.followsNeeded(followCount) > 0

    /**
     * [note] put into [current] (newest first). Filling, each author keeps
     * only their newest [PER_FOLLOW]; null when [note] is the one left out,
     * so the caller can forget it was seen.
     */
    fun insert(current: List<FeedNote>, note: FeedNote, filling: Boolean, maxNotes: Int): List<FeedNote>? {
        val index = current.indexOfFirst { it.createdAt < note.createdAt }.let { if (it < 0) current.size else it }
        val list = current.toMutableList().apply { add(index, note) }
        if (filling) {
            val theirs = list.filter { it.pubkey == note.pubkey }
            if (theirs.size > PER_FOLLOW) {
                val dropped = theirs.last()
                list.remove(dropped)
                if (dropped === note) return null
            }
        }
        return if (list.size > maxNotes) list.subList(0, maxNotes).toList() else list
    }

    /**
     * The two groups as drawn. Screened, someone followed after their posts
     * came in moves out of the strangers into the follows group at once
     * (below the strangers), as on iPhone (`HashtagsFeedViews.shownFollows`,
     * Logen 2026-12-04). The model keeps them where they arrived; only what's
     * drawn moves. Filling, each followed person still shows at most
     * [PER_FOLLOW]. Under the Web of Trust the groups are drawn as they are.
     */
    fun split(
        fromFollows: List<FeedNote>,
        fromOthers: List<FeedNote>,
        followed: Set<String>,
        screened: Boolean,
        filling: Boolean,
    ): Pair<List<FeedNote>, List<FeedNote>> {
        if (!screened) return fromFollows to fromOthers
        val followedLower = followed.mapTo(HashSet()) { it.lowercase() }
        val (moved, strangers) = fromOthers.partition { it.pubkey.lowercase() in followedLower }
        if (moved.isEmpty()) return fromFollows to fromOthers
        val follows = fromFollows + moved
        if (!filling) return follows to strangers
        val counts = HashMap<String, Int>()
        return follows.filter { note ->
            val n = (counts[note.pubkey.lowercase()] ?: 0) + 1
            counts[note.pubkey.lowercase()] = n
            n <= PER_FOLLOW
        } to strangers
    }

    /**
     * A row's key in the follows group. A row that moves there from the
     * strangers gets a new key, so the list doesn't scroll along with it:
     * the reader stays where they were and the next stranger slides up.
     */
    fun followsKey(id: String): String = "follows-$id"

    /**
     * Screened, the strangers come first and the follows group after them,
     * so a follow adds rows below the reader instead of above. Under the
     * Web of Trust the follows lead, as before.
     */
    fun strangersFirst(screened: Boolean): Boolean = screened

    /**
     * Thread cards split into (follows, strangers). Screened, a card with any
     * stranger's post stays with the strangers, where it already was: a
     * follow must not lift it out from under the reader. Otherwise a card
     * goes with the follows when anyone you follow posted in it.
     */
    fun <T> partitionThreads(
        threads: List<T>,
        noteIds: (T) -> List<String>,
        followIds: Set<String>,
        strangerIds: Set<String>,
        screened: Boolean,
    ): Pair<List<T>, List<T>> = threads.partition { thread ->
        val ids = noteIds(thread)
        ids.any { it in followIds } && !(screened && ids.any { it in strangerIds })
    }
}
