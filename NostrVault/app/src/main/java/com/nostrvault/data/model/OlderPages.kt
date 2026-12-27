package com.nostrvault.data.model

/**
 * Where a feed that asks relays for older pages stands: what the next page asks for, and whether
 * the end is reached. One slow or empty page isn't the end. Twin: FeedPageEnd in
 * RelaysFeedSelection.swift.
 */
class OlderPages {
    /** Every relay said there is nothing older, or [MAX_QUIET] pages in a row brought nothing. */
    var reached = false
        private set

    /** Pages in a row where some relay was silent and the others had nothing. */
    private var quiet = 0

    /** Pages in a row where everything that came is hidden here (trust, blocks, muted words, spam). */
    private var hidden = 0

    /** How far back the hidden posts went: the next page starts there, not at the oldest post on screen. */
    private var hiddenBack: Long? = null

    /** The `until` of the next page, in seconds, for a list that ends at [oldestShown]. */
    fun until(oldestShown: Long): Long = minOf(oldestShown, hiddenBack ?: oldestShown)

    /**
     * A page is over: [added] posts went into the list and [answered] of the [asked] relays finished.
     * [hiddenOldest] is the oldest hidden post of each relay that sent only older ones we don't show.
     * With no answer at all (offline) the next scroll simply asks again.
     *
     * @return true to ask for the next page now: nothing new is on screen, so nobody can scroll to it.
     */
    fun pageDone(added: Int, answered: Int, asked: Int, hiddenOldest: Collection<Long> = emptyList()): Boolean {
        if (added > 0) {
            quiet = 0
            hidden = 0
            hiddenBack = null
            return false
        }
        if (hiddenOldest.isNotEmpty()) {
            quiet = 0
            // The newest of them, so no relay's posts are jumped over.
            hiddenBack = hiddenOldest.max()
            hidden = (hidden + 1) % MAX_HIDDEN
            return hidden != 0
        }
        if (answered == 0 && asked > 0) return false
        quiet += 1
        reached = answered >= asked || quiet >= MAX_QUIET
        return false
    }

    companion object {
        const val MAX_QUIET = 3
        /** Hidden pages asked for by themselves; after that the next scroll asks. */
        const val MAX_HIDDEN = 3
    }
}
