package com.nostrvault.data.model

/**
 * Where a tapped notification lands on the Vault tab's "Recent" list: its own
 * line (a reply, mention, quote or zap with words) or the folded line for the
 * post a like, repost or zap is about, outlined and marked seen, with the post
 * one more tap away (Logen 2026-12-07). With no such line the tap keeps the
 * Notes / Likes / Zaps landing it had before.
 *
 * Pure logic so unit tests can pin it. Port of iOS Models/VaultActivityFocus.swift (#3215).
 */
object VaultActivityFocus {
    /**
     * How long the Vault list is searched for the line before the tap falls
     * back to Notes / Likes / Zaps: 16 looks [LINE_WAIT_MS] apart, about 4 s,
     * for an event still arriving or a list still rebuilding on its debounce.
     */
    const val LINE_WAIT_TRIES = 16
    const val LINE_WAIT_MS = 250L

    private val LINE_TYPES = setOf("mention", "reply", "quote", "repost", "reaction", "zap")

    /** The notification types whose tap opens their Vault line. DMs, follows and groups keep their own routes. */
    fun opensVaultLine(type: String): Boolean = type in LINE_TYPES

    /**
     * The id of the line for the notifying event [eventId]: its own line, else
     * the [type]'s folded line on one of [targetIds]. Null when [lines] has none.
     */
    fun lineId(lines: List<VaultActivity>, type: String, eventId: String, targetIds: List<String>): String? {
        if (lines.any { it.id == eventId }) return eventId
        val kind = foldKind(type) ?: return null
        for (target in targetIds) {
            val id = VaultActivity.foldId(kind, target)
            if (lines.any { it.id == id }) return id
        }
        return null
    }

    /**
     * The post a like, repost or zap is about, from the copy the notification
     * carried: the post itself when it came along ([carriedTargetId]), else the
     * notifying event's last `e` tag (NIP-25). Null for the other types.
     */
    fun targetId(type: String, carriedTargetId: String?, eventTags: List<List<String>>?): String? {
        if (foldKind(type) == null) return null
        carriedTargetId?.let { return it }
        return eventTags?.lastOrNull { it.size >= 2 && it[0] == "e" && it[1].length == 64 }?.get(1)
    }

    /** A line is new when it is newer than the last visit and was not landed on since: a tap marks its own line seen. */
    fun isUnread(createdAt: Long, since: Long, lineId: String, seen: Set<String>): Boolean =
        createdAt > since && lineId !in seen

    private fun foldKind(type: String): VaultActivity.Kind? = when (type) {
        "reaction" -> VaultActivity.Kind.REACTION
        "repost" -> VaultActivity.Kind.REPOST
        "zap" -> VaultActivity.Kind.ZAP
        else -> null
    }
}
