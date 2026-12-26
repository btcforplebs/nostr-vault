package com.nostrvault.ui.screens.dm

import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.groups.GroupReply
import com.nostrvault.service.DMMessage

/**
 * What a DM reply shows (DMReply): the strip on a reply bubble and the
 * "Replying to" bar over the box, using the group chat's views
 * (GroupReplyQuote / GroupReplyBar). Apple twin: DMReply.swift (Tory).
 */
internal object DMReplyQuote {
    /** The strip on [m]: its parent's author and first line, or "Earlier message" when it isn't loaded. */
    fun quote(m: DMMessage, byRumorId: Map<String, DMMessage>, me: String, profiles: Map<String, FeedProfile>): Pair<String, String>? {
        val id = m.replyTo ?: return null
        val p = byRumorId[id] ?: return "Earlier message" to "Not loaded"
        return (if (p.senderPubkey == me) "You" else DMRoomNames.name(p.senderPubkey, profiles)) to GroupReply.preview(p.content, profiles)
    }

    /** Who the bar says you're replying to. */
    fun barName(p: DMMessage, me: String, profiles: Map<String, FeedProfile>): String =
        if (p.senderPubkey == me) "yourself" else DMRoomNames.name(p.senderPubkey, profiles)

    /** A message can be replied to once it has a NIP-17 rumor id and is sent. */
    fun canReply(m: DMMessage): Boolean = m.rumorId != null && m.sendState == null && !m.isNIP04
}
