package com.nostrvault.service

import com.nostrvault.data.model.GlobalSearchResults
import com.nostrvault.data.model.MuteRules

/**
 * Search never puts someone you blocked in front of you: not their profile,
 * not a note that shows them (author, reposter, reposted author, parent), and
 * so not the links and hashtags those notes carry. Results are only hidden,
 * so unblocking brings them back on the next search (iOS SearchBlockFilter).
 */
object SearchBlockFilter {

    fun apply(
        results: GlobalSearchResults,
        blocked: Set<String>,
        authorOf: (String) -> String? = { null },
    ): GlobalSearchResults {
        if (blocked.isEmpty()) return results
        return GlobalSearchResults(
            profiles = results.profiles.filter { it.pubkey !in blocked },
            notes = results.notes.filter { !FeedFilterEngine.involvesBlocked(it, blocked, authorOf) },
        )
    }

    /**
     * Notes your mute rules hide (muted words, hashtags, threads) are left out
     * of search too, as they are in the feeds; your own notes never are.
     */
    fun applyMutes(results: GlobalSearchResults, mutes: MuteRules, ownPubkeys: Set<String>): GlobalSearchResults {
        if (mutes.isEmpty) return results
        return results.copy(notes = results.notes.filter { !FeedFilterEngine.mutedFor(it, mutes, ownPubkeys) })
    }
}
