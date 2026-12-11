package com.nostrvault.ui.screens.profile

import com.nostrvault.data.model.FeedNote

/**
 * Where each relay is in a profile's timeline, so paging back never skips.
 *
 * Paging used to ask every relay for notes older than the oldest note in the
 * merged list. One sparse relay that reaches far back (50 notes going back to
 * October) dragged that cursor past what a dense relay had sent (50 notes back
 * to Dec 3), so the dense relay was next asked for notes before October and
 * everything it held between was never asked for: jb55's Dec 3 → Nov 5 gap.
 *
 * Now each relay is paged from the oldest note IT sent ([untilFor]). And a
 * note older than where a relay still paging has got to ([frontier]) is held
 * back ([admit]) until that relay catches up ([release]), so the list never
 * shows a note with a hole above it that a later page would fill out of sight.
 *
 * A relay stops holding notes back once it answers a page with fewer notes
 * than asked for (it reached its end) or fails to answer one; it is still
 * paged. It is not asked again once a page brings nothing older than its
 * cursor. Callbacks come from any thread.
 */
class ProfileRelayCursors(private val pageLimit: Int = PAGE_LIMIT) {
    private class Relay {
        /** Oldest created_at (seconds) this relay has sent; null before its first note. */
        var oldest: Long? = null
        /** The cursor a page was asked from; [Long.MAX_VALUE] for the opening page. */
        var askedUntil = Long.MAX_VALUE
        var round = true
        var sent = 0
        var progressed = false
        /** No longer holds notes back. */
        var settled = false
        /** Nothing older left: not asked again. */
        var done = false
    }

    private val relays = mutableMapOf<String, Relay>()
    private val held = mutableListOf<FeedNote>()

    private fun relay(url: String) = relays.getOrPut(url) { Relay() }

    /** [relayUrl] sent a note of this list, created at [createdAt] seconds. */
    @Synchronized fun seen(relayUrl: String, createdAt: Long) {
        val r = relay(relayUrl)
        r.oldest = r.oldest?.let { minOf(it, createdAt) } ?: createdAt
        if (!r.round) return
        r.sent++
        if (createdAt < r.askedUntil) r.progressed = true
    }

    /** [relayUrl] sent EOSE for the page it was asked (the opening one or an older one). */
    @Synchronized fun answered(relayUrl: String) {
        val r = relay(relayUrl)
        if (!r.round) return
        r.round = false
        if (!r.progressed) { r.done = true; r.settled = true } else if (r.sent < pageLimit) r.settled = true
    }

    /** [relayUrl] could not be reached or never answered an older page. */
    @Synchronized fun missed(relayUrl: String) {
        val r = relay(relayUrl)
        if (!r.round) return
        r.round = false
        r.settled = true
    }

    /**
     * The `until` to page [relayUrl] from, opening its next round; null when
     * it has nothing older. A relay that has sent nothing yet is paged from
     * [fallback], the oldest note on screen.
     */
    @Synchronized fun untilFor(relayUrl: String, fallback: Long): Long? {
        val r = relay(relayUrl)
        if (r.done) return null
        val until = r.oldest ?: fallback
        r.askedUntil = until; r.round = true; r.sent = 0; r.progressed = false
        return until
    }

    /**
     * Notes older than this may still have a gap above them: the newest
     * cursor among relays still paging. Null when no relay holds notes back.
     */
    @Synchronized fun frontier(): Long? =
        relays.values.filter { !it.settled }.mapNotNull { it.oldest }.maxOrNull()

    /** True to show [note] now; false and it is held until [release]. */
    @Synchronized fun admit(note: FeedNote): Boolean {
        val f = frontier()
        if (f == null || seconds(note) >= f) return true
        held.add(note)
        return false
    }

    /** Held notes no relay still paging can leave a gap above; removed from the hold. */
    @Synchronized fun release(): List<FeedNote> {
        if (held.isEmpty()) return emptyList()
        val f = frontier()
        val out = held.filter { f == null || seconds(it) >= f }
        held.removeAll(out)
        return out
    }

    /**
     * [shown] without the notes below the frontier, which go back on hold
     * (web's clip). A note admitted before a denser relay sent anything (a
     * fast sparse relay's October notes, or the cached first page) would
     * otherwise stay with a gap above it that paging never reaches; null
     * when nothing moved.
     */
    @Synchronized fun clip(shown: List<FeedNote>): List<FeedNote>? {
        val f = frontier() ?: return null
        val below = shown.filter { seconds(it) < f }
        if (below.isEmpty()) return null
        held.addAll(below)
        return shown - below.toSet()
    }

    /** Every held note, for a stream that is closing. */
    @Synchronized fun flush(): List<FeedNote> = held.toList().also { held.clear() }

    private fun seconds(note: FeedNote) = note.createdAt.time / 1000

    companion object {
        /** The `limit` of every profile notes page (NostrService.ProfileStream). */
        const val PAGE_LIMIT = 50
    }
}

/** One profile stream's cursors: its notes and its Tagged list page apart. */
class ProfileStreamCursors {
    val notes = ProfileRelayCursors()
    val tagged = ProfileRelayCursors()

    fun of(tagged: Boolean) = if (tagged) this.tagged else notes

    /** An EOSE: the opening page answers for both lists, an older page for its own. */
    fun onEose(subId: String, relayUrl: String) = forSub(subId).forEach { it.answered(relayUrl) }

    /** An older page that relay never answered. */
    fun onMissed(subId: String, relayUrl: String) = forSub(subId).forEach { it.missed(relayUrl) }

    private fun forSub(subId: String) = when {
        subId.startsWith("profile-") -> listOf(notes, tagged)
        subId.startsWith("older-tagged-") -> listOf(tagged)
        subId.startsWith("older-") -> listOf(notes)
        else -> emptyList()
    }
}
