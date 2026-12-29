package com.nostrvault.ui.screens.groups

import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.MuteRules
import com.nostrvault.data.model.PeopleSearchRank
import com.nostrvault.data.model.groups.GroupList10009
import com.nostrvault.data.model.groups.GroupMessage
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.model.groups.GroupWebFold
import com.nostrvault.service.groups.GroupService
import com.nostrvault.ui.components.NostrMentions

/**
 * Group chats in the Messages search: the joined groups' names, then the messages of them already on this
 * device. Pure and local, as DMInboxSearch: nothing is asked of a relay and the typed words stay here.
 * Apple twin: Models/Groups/GroupSearch.swift; web: net/group-search.js.
 */
internal object GroupSearch {
    /** One group found. [message] is the newest one with the words and [excerpt] its text around them; both null when the name matched. */
    data class Hit(val entry: GroupList10009.Entry, val message: GroupMessage? = null, val excerpt: String? = null)

    /** Groups found by name first, then by message, each in the list's order. */
    fun find(
        query: String,
        entries: List<GroupList10009.Entry>,
        states: Map<GroupRef, GroupService.GroupState>,
        profiles: Map<String, FeedProfile>,
        /** False for a message a search must not give away ([isShown]). */
        shown: (GroupMessage) -> Boolean,
    ): List<Hit> {
        val q = PeopleSearchRank.fold(query)
        if (q.isEmpty()) return emptyList()
        val (named, others) = entries.partition { PeopleSearchRank.fold(GroupsViewModel.displayName(it, states[it.ref])).contains(q) }
        return named.map { Hit(it) } + others.mapNotNull { entry ->
            states[entry.ref]?.messages.orEmpty().asReversed().firstNotNullOfOrNull { m ->
                val text = words(m, profiles)
                if (PeopleSearchRank.fold(text).contains(q) && shown(m)) Hit(entry, m, excerpt(text, q)) else null
            }
        }
    }

    /**
     * Whether a search may find [m]: not one folded behind Reveal (GroupWebFold: outside your web, or blocked),
     * nor someone else's in a muted thread or with a muted word, which rings no alert either (GroupMessageAlerts).
     */
    fun isShown(m: GroupMessage, trusted: Set<String>, blocked: Set<String>, own: Set<String>, mutes: MuteRules): Boolean =
        GroupWebFold.fold(m, trusted, blocked, own, revealed = emptySet()) == GroupWebFold.Fold.SHOWN &&
            (m.isFromMe || m.senderPubkey.lowercase() in own || !mutes.hides(m.id, m.content, emptyList(), m.replyTo))

    /** A message as it reads in the chat: @names for codes, and no photo or video link, whose random letters match ordinary words. */
    fun words(m: GroupMessage, profiles: Map<String, FeedProfile>): String =
        NostrMentions.toPlainText(GroupChatMedia.parts(m.content, m.media).text, profiles)

    /** [text] on one line, from a little before the [folded] query, so a two-line row shows it. */
    fun excerpt(text: String, folded: String): String {
        val flat = text.replace('\n', ' ').trim()
        val at = PeopleSearchRank.fold(flat).indexOf(folded)
        if (at <= 0) return flat.take(MAX)
        // Folding can change the length ("ﬁ" is two letters), so find how much of the text folds to what comes before.
        var low = 0
        var high = flat.length
        while (low < high) {
            val mid = (low + high) / 2
            if (PeopleSearchRank.fold(flat.take(mid)).length > at) high = mid else low = mid + 1
        }
        var start = (low - 1 - BEFORE).coerceAtLeast(0)
        if (start > 0 && flat[start].isLowSurrogate()) start--
        val cut = flat.substring(start).take(MAX).trim()
        return if (start > 0) "…$cut" else cut
    }

    private const val BEFORE = 40
    private const val MAX = 160
}
