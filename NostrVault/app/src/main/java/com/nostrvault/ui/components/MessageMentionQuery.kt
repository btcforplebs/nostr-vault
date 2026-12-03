package com.nostrvault.ui.components

import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.PeopleSearchRank
import com.nostrvault.relay.HavenBridge

/**
 * The `@name` typed in a chat's message box (DM or group), whom it may name, and what replaces
 * it. Only the chat's own members are offered: in a DM nobody else would receive the message, and
 * a group's mention is for its people. The pick goes in as `nostr:nprofile1…` text. Pure, so JVM
 * tests run it; the feed's compose box keeps its own picker (ComposeNoteViewModelMentions).
 */
object MessageMentionQuery {
    /** An `@query` being typed: [start] is the `@`, [end] the caret. */
    data class Active(val start: Int, val end: Int, val query: String)

    const val LIMIT = 8

    /**
     * The `@query` the caret is in, or null. The `@` must start a word, so `foo@bar.com` doesn't
     * open the picker, and the query holds no whitespace (same rule as the feed's picker).
     */
    fun at(text: String, caret: Int): Active? {
        val end = caret.coerceIn(0, text.length)
        var i = end
        while (i > 0) {
            val ch = text[i - 1]
            if (ch == '@') {
                val start = i - 1
                if (start > 0 && !text[start - 1].isWhitespace()) return null
                return Active(start, end, text.substring(start + 1, end))
            }
            if (ch.isWhitespace()) return null
            i--
        }
        return null
    }

    /**
     * The members of this chat that [query] names, best match first, never [me]. An empty query
     * offers everyone, by name. A member without a loaded profile is offered by key, so they can
     * still be named; their name is the start of their key.
     */
    fun candidates(members: Collection<String>, profiles: Map<String, FeedProfile>, query: String, me: String): List<FeedProfile> {
        val folded = PeopleSearchRank.fold(query)
        val people = members.map { it.lowercase() }.distinct().filter { it != me.lowercase() && it.length == 64 }
            .map { profiles[it] ?: FeedProfile(it) }
        if (folded.isEmpty()) return people.sortedBy { PeopleSearchRank.fold(it.bestName) }.take(LIMIT)
        return people.mapNotNull { p ->
            val m = PeopleSearchRank.match(folded, PeopleSearchRank.person(p))
                ?: if (p.pubkey.startsWith(folded)) PeopleSearchRank.Match.PREFIX else null
            if (m == null || m >= PeopleSearchRank.Match.ABOUT_ONLY) null else m to p
        }.sortedWith(compareBy({ it.first }, { PeopleSearchRank.fold(it.second.bestName) })).map { it.second }.take(LIMIT)
    }

    /** What a pick puts in the text: its nprofile and a space after it. */
    fun insertion(pubkey: String): String? = HavenBridge.encodeNprofile(pubkey)?.let { "nostr:$it " }

    /** [text] with [active] replaced by [insertion], and where the caret goes after it. */
    fun apply(text: String, active: Active, insertion: String): Pair<String, Int> {
        val end = active.end.coerceAtMost(text.length)
        return text.substring(0, active.start) + insertion + text.substring(end) to active.start + insertion.length
    }

    /**
     * Who a group message names, for its `p` tags (NIP-29 kind 9). Never used for a DM: in NIP-17
     * the `p` tags are the chat itself, so a mention there is text only.
     */
    fun groupPTags(text: String): List<String> =
        NostrMentions.mentionedPubkeys(text).map { it.lowercase() }.filter { it.length == 64 }.take(MAX_P_TAGS)

    private const val MAX_P_TAGS = 20
}
