package com.nostrvault.service

import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.MuteRules
import com.nostrvault.data.model.muteRulesForActiveAccount

/**
 * The feed's mute-list check for a post drawn outside the filtered list: a
 * reply's thread root or parent, a quoted post, a bare repost's original.
 * The filter only hides a muted post from the list; it stays in the caches
 * those surfaces read, so each has to ask again (RESEARCH muted words check
 * 2026-12-07 §3 A-C, Logen "scruples"). Same rule as the list:
 * [FeedFilterEngine.mutedFor], so your own accounts' posts are never hidden.
 * Apple: FeedThreadGrouping.groupFeed `hides` + MutedParentLine.
 */
class FeedMuteCheck(private val rules: MuteRules, private val ownPubkeys: Set<String>) {
    val isEmpty: Boolean get() = rules.isEmpty

    fun hides(note: FeedNote): Boolean = FeedFilterEngine.mutedFor(note, rules, ownPubkeys)

    /** Hidden only by a muted word: the list keeps it as a line with Show. */
    fun hidesByWordOnly(note: FeedNote): Boolean = FeedFilterEngine.mutedByWordOnlyFor(note, rules, ownPubkeys)

    /** Hidden for good, by a muted thread or hashtag: a word-only hide still folds its thread into one row. */
    fun hidesOutright(note: FeedNote): Boolean = FeedFilterEngine.mutedBeyondWordsFor(note, rules, ownPubkeys)

    /** [note] as a conversation may pull it in: never a [blocked] person's, nor one hidden outright. */
    fun asContext(note: FeedNote?, blocked: Set<String>): FeedNote? =
        note?.takeIf { it.pubkey !in blocked && !hidesOutright(it) }

    companion object {
        val NONE = FeedMuteCheck(MuteRules.NONE, emptySet())
    }
}

/** The active account's check, as the feed filter would apply it now. */
fun FeedService.feedMuteCheck(): FeedMuteCheck {
    val rules = configStore.config.value.muteRulesForActiveAccount()
    return if (rules.isEmpty) FeedMuteCheck.NONE else FeedMuteCheck(rules, deviceAccountHexes())
}
