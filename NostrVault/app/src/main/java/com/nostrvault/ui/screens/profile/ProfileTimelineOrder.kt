package com.nostrvault.ui.screens.profile

import com.nostrvault.data.model.FeedNote

/**
 * New posts above a profile that was here already: after a refresh, or back
 * on a page left open. The opening page brings each relay's newest 50; when
 * one had more since the last look, the rest are missing between those and
 * what was here. So that stretch gets cursors of its own, from now down to
 * [joinAt]. Twin of iOS `ProfileCatchUp`.
 */
internal class ProfileCatchUp(
    /** Nothing at or before this can be missing. */
    val joinAt: Long,
    /** The posts that were on the page. */
    val kept: Set<String>,
) {
    val cursors = ProfileRelayCursors()

    /** Every relay is past the stretch, or was set aside. */
    val isFilled: Boolean get() { cursors.finish(joinAt); return !cursors.isEmpty && !cursors.hasMore }

    /** Loaded again before it was filled: from now again, down to the same posts. */
    fun again() = ProfileCatchUp(joinAt, kept)
}

/**
 * Which posts of a list are on the page and which wait. The list runs newest
 * to oldest and ends where a gap could start (Logen 12-23: "load
 * chronological or stop"). Twin of iOS `ProfileTimelineOrder`.
 *
 * While the page opens and a relay hasn't answered, an unbroken run of the
 * newest posts shows early. Early posts are taken back if the relays turn out
 * to hold newer ones above them, never from under someone reading them.
 */
internal object ProfileTimelineOrder {
    data class Lists(
        val shown: List<FeedNote> = emptyList(),
        val held: List<FeedNote> = emptyList(),
        /** Ids shown before every relay had answered. */
        val early: Set<String> = emptySet(),
        /** The list ends above a stretch of new posts still to come; what was here waits under it. */
        val cut: Boolean = false,
    )

    /** Longest pause between two posts an early run goes over. */
    const val EARLY_GAP_S = 2 * 86_400L

    private val FeedNote.at get() = createdAt.time / 1000

    /** Newest first; posts of one moment stay in the order they came. */
    private fun sorted(lists: Lists, adding: List<FeedNote>) = (lists.shown + lists.held + adding).sortedByDescending { it.createdAt }

    /** [trusted]: posts of the last visit, which had no gap between them. */
    fun place(
        lists: Lists,
        adding: List<FeedNote>,
        cursors: ProfileRelayCursors,
        catchUp: ProfileCatchUp?,
        trusted: Set<String>,
        readerAtTop: Boolean,
    ): Lists {
        if (catchUp != null && !catchUp.isFilled) return placeAbove(catchUp, lists, adding, cursors, trusted, readerAtTop)
        val all = sorted(lists, adding)
        val shownIds = lists.shown.ids()
        // Filled: what was here is one list with the new posts.
        val firm = (shownIds + catchUp?.kept.orEmpty().intersect(all.ids())) - lists.early
        val settled = cursors.isSettled
        val floor = cursors.floor
        fun clears(n: FeedNote) = floor == null || n.at >= floor

        var ready: Set<String> = if (settled) all.filter(::clears).ids() else {
            val bottom = all.lastOrNull { it.id in firm }
            if (bottom != null) all.filter { it.at >= bottom.at && clears(it) }.ids() // late posts go in by date, nothing below comes on
            else earlyRun(all.filter(::clears), trusted).let { run ->
                val low = lists.shown.lastOrNull()?.at
                if (low == null || !cursors.isHeldUp) run else run - all.filter { it.at < low }.ids()
            }
        }
        // More of a relay's page may still go in between its first posts and the last visit's.
        if (!settled && firm.isEmpty() && cursors.isReceiving && shownIds.isNotEmpty() && ready.any { it in trusted }) ready = ready intersect shownIds

        var next = firm + ready
        val earlyShown = shownIds intersect lists.early
        if (!readerAtTop && earlyShown.isNotEmpty()) {
            // Someone is reading them: they stay, and posts above them wait while the days between may be missing.
            next = next + earlyShown
            val top = lists.shown.first().at
            if (!settled || (floor ?: Long.MIN_VALUE) > top) next = next - all.filter { it.at > top && it.id !in shownIds }.ids()
        }
        if (next.isEmpty()) next = shownIds
        val early = next - firm
        return split(all, next, if (settled) early - ready else early, cut = false)
    }

    private fun earlyRun(notes: List<FeedNote>, trusted: Set<String>): Set<String> {
        val run = HashSet<String>()
        var last: FeedNote? = null
        for (n in notes) {
            val l = last
            if (l != null && l.at - n.at > EARLY_GAP_S && !(l.id in trusted && n.id in trusted)) break
            run.add(n.id)
            last = n
        }
        return run
    }

    /**
     * While the stretch above what was here isn't filled. At the top the new
     * posts show, down to where one could be missing, and the old ones wait.
     * Someone reading further down keeps the old ones and the new ones wait.
     */
    private fun placeAbove(
        gap: ProfileCatchUp, lists: Lists, adding: List<FeedNote>, cursors: ProfileRelayCursors, trusted: Set<String>, readerAtTop: Boolean,
    ): Lists {
        fun wasHere(n: FeedNote) = n.at <= gap.joinAt || n.id in gap.kept
        // What was here pages on as if nothing new had come.
        val old = place(Lists(lists.shown.filter(::wasHere), lists.held.filter(::wasHere), lists.early), adding.filter(::wasHere), cursors, null, trusted, readerAtTop)
        val all = sorted(lists, adding)
        val shownIds = lists.shown.ids()
        var next = if (lists.cut) shownIds else shownIds + old.shown.ids()
        var cut = lists.cut
        val floor = gap.cursors.floor
        if (floor != null && (readerAtTop || cut)) {
            var new = all.filter { it.at >= floor }.ids()
            val top = lists.shown.firstOrNull()?.at
            if (!readerAtTop && top != null) {
                if (floor > top) new = emptySet() // days may be missing above the reader
                new = new + shownIds
            }
            if (new.isNotEmpty()) { next = new; cut = true }
        } else if (floor == null && readerAtTop && !gap.cursors.isReceiving) {
            // Nothing is missing as far as anyone has said: one list. Before any relay has, only when the days run on.
            val new = all.filterNot(::wasHere)
            val days = new.map { it.at } + gap.joinAt
            if (gap.cursors.isHeard || days.zipWithNext().all { (a, b) -> a - b <= EARLY_GAP_S }) { next = new.ids() + old.shown.ids(); cut = false }
        }
        var early = old.early + lists.early
        if (!gap.cursors.isSettled) early = early + all.filter { !wasHere(it) && it.id in next }.ids()
        else if (cut && floor != null) early = early - all.filter { it.at >= floor }.ids()
        return split(all, next, early, cut)
    }

    private fun split(all: List<FeedNote>, shown: Set<String>, early: Set<String>, cut: Boolean): Lists {
        val (on, off) = all.partition { it.id in shown }
        return Lists(on, off, early, cut)
    }

    private fun List<FeedNote>.ids(): Set<String> = mapTo(HashSet(size)) { it.id }
}

/** What the bottom of a profile's list shows. Twin of iOS `ProfileListEnd`. */
enum class ProfileListEnd {
    /** A page is on its way. */
    LOADING,
    /** More may be older: asked for as it comes on screen. */
    MORE,
    /** No relay answered: say so, with Try again. */
    NO_ANSWER,
    /** Several pages brought nothing for this tab: carry on by hand. */
    PAUSED,
    /** Nothing older. */
    END;

    companion object {
        fun of(hasMore: Boolean, loading: Boolean, noAnswer: Boolean, paused: Boolean): ProfileListEnd = when {
            loading -> LOADING
            !hasMore -> END
            noAnswer -> NO_ANSWER
            paused -> PAUSED
            else -> MORE
        }
    }
}
