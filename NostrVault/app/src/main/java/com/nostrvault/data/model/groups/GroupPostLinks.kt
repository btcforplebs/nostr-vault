package com.nostrvault.data.model.groups

import com.nostrvault.util.findAllOnce

/**
 * A group link standing in a post, a reply or a message (Logen 12-16: a link
 * in a post opens the group's preview, whose one Join opens the chat):
 * `https://nostrvault.app/g/…`, `nostrvault://group?ref=…`, and a
 * `nostr:naddr1…` of a kind 39000. Before this the web link opened the web
 * page, the app link went nowhere (not a link in the text) and the naddr was a
 * quote card that never loaded. Pure, so JVM tests run it.
 * Apple twin: Views/Groups/GroupLinkTap.swift; web: net/group-link.js postGroupLink.
 */
object GroupPostLinks {
    /** An app link in a post's text, tappable like a web link. */
    val APP_LINK = Regex("""nostrvault://group\?[^\s<>"]*[^\s<>".,;:!?)'\]]""", RegexOption.IGNORE_CASE)

    private val TOKEN = Regex(
        """https?://[^\s<>"]*[^\s<>".,;:!?)'\]]|nostrvault://group\?[^\s<>"]*[^\s<>".,;:!?)'\]]|nostr:naddr1[a-z0-9]+""",
        RegexOption.IGNORE_CASE,
    )

    /** The group [link] names (ref text for [GroupRef.parse], and its code), or null when it isn't a group link. */
    fun invite(link: String): GroupLink.Invite? {
        val s = link.trim()
        return when {
            s.startsWith("nostr:", ignoreCase = true) ->
                s.substring(6).takeIf { isGroupNaddr(it) }?.let { GroupLink.Invite(it.lowercase(), null) }
            s.startsWith("nostrvault://", ignoreCase = true) -> GroupLink.fromAppLink(s)
            else -> GroupLink.fromWebLink(s)
        }
    }

    fun isGroupLink(link: String): Boolean = invite(link) != null

    /** An `naddr1…` whose kind is 39000 (a group's metadata), relay hint or not. */
    fun isGroupNaddr(naddr: String): Boolean {
        val payload = Bech32Tlv.decode(naddr.trim().lowercase(), "naddr") ?: return false
        var i = 0
        while (i + 2 <= payload.size) {
            val type = payload[i].toInt() and 0xFF
            val length = payload[i + 1].toInt() and 0xFF
            i += 2
            if (i + length > payload.size) return false
            if (type == 3 && length == 4) {
                val kind = (i until i + 4).fold(0L) { acc, j -> (acc shl 8) or (payload[j].toLong() and 0xFF) }
                return kind == GroupKinds.METADATA.toLong()
            }
            i += length
        }
        return false
    }

    /** Every group link in [text], once each by group, in order: (the link as written, its invite). */
    fun inText(text: String): List<Pair<String, GroupLink.Invite>> {
        val out = mutableListOf<Pair<String, GroupLink.Invite>>()
        for (m in TOKEN.findAllOnce(text)) {
            val inv = invite(m.value) ?: continue
            if (out.none { it.second.ref == inv.ref }) out += m.value to inv
        }
        return out
    }

    /** What a group link reads as in a post: "Group host'id", else just "Group". */
    fun label(invite: GroupLink.Invite): String =
        when (val p = GroupRef.parse(invite.ref, allowLoopbackWs = true)) {
            is GroupRef.Parsed.Ok -> "Group ${p.ref.canonicalId}"
            else -> "Group"
        }
}
