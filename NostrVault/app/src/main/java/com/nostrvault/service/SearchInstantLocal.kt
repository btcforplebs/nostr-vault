package com.nostrvault.service

import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.GlobalSearchResults
import com.nostrvault.data.model.PeopleSearchRank
import com.nostrvault.data.model.SearchTermMatcher

/**
 * Global search's instant pass: what this device already holds in memory (the
 * saved profiles and the feed's notes), matched on every keystroke, before the
 * 300 ms pause and the sockets. What the relays stream in then joins it.
 * Pure, and run off the main thread. iOS twin: `SearchInstantLocal.swift`.
 */
object SearchInstantLocal {
    /** Most notes and people the pass hands over; the streamed answer brings the rest. */
    const val MAX_NOTES = 200
    const val MAX_PROFILES = 200

    /**
     * The saved people (ranked) and notes (newest first) that match. Notes by
     * [skipAuthors] are left out before the cut, so your own posts can't push
     * out everyone else's. [isCancelled] is polled, so a newer key stops it.
     */
    fun match(
        query: String,
        matcher: SearchTermMatcher,
        profiles: Collection<FeedProfile>,
        notes: Collection<FeedNote>,
        circle: PeopleSearchRank.Circle,
        blocked: Set<String> = emptySet(),
        skipAuthors: Set<String> = emptySet(),
        isCancelled: () -> Boolean = { false },
    ): GlobalSearchResults {
        val people = ArrayList<FeedProfile>()
        var checked = 0
        for (profile in profiles) {
            if (++checked % 512 == 0 && isCancelled()) return GlobalSearchResults()
            if (matcher.matchesProfile(profile)) people += profile
        }
        val found = ArrayList<FeedNote>()
        for (note in notes) {
            if (++checked % 512 == 0 && isCancelled()) return GlobalSearchResults()
            if (note.kind != 1 || note.pubkey.lowercase() in skipAuthors) continue
            if (matcher.matchesNote(note.content, note.tags)) found += note
        }
        return GlobalSearchResults(
            profiles = PeopleSearchRank.rank(
                people, query, circle, blocked, keepUnmatched = true, limit = MAX_PROFILES, person = PeopleSearchRank::person,
            ),
            notes = found.sortedByDescending { it.createdAt.time }.distinctBy { it.id }.take(MAX_NOTES),
        )
    }

    /** [streamed], whose profiles may be newer, then what only [instant] holds. */
    fun union(streamed: GlobalSearchResults, instant: GlobalSearchResults): GlobalSearchResults {
        if (instant.isEmpty) return streamed
        val people = streamed.profiles.mapTo(HashSet()) { it.pubkey }
        val notes = streamed.notes.mapTo(HashSet()) { it.id }
        return GlobalSearchResults(
            profiles = streamed.profiles + instant.profiles.filter { it.pubkey !in people },
            notes = streamed.notes + instant.notes.filter { it.id !in notes },
        )
    }
}
