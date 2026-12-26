package com.nostrvault.data.model.groups

/**
 * NIP-29 group values shown by the Messages tab (groups rebuild D1,
 * RESEARCH/NV_GROUPS_REBUILD_PLAN_2026_12_03.md). Restored in spirit from the
 * October GroupService parsing (f20bc9d6f^) and trimmed: members and admins
 * are read the NIP-29 way (roles are every entry after the pubkey). Pure, so
 * JVM tests run it. Apple twin: Models/Groups/GroupModels.swift.
 */

/** Name, picture, banner and about from a kind 39000. */
data class GroupInfo(
    val ref: GroupRef,
    val name: String,
    val picture: String,
    val about: String,
    val isPrivate: Boolean,
    val isClosed: Boolean,
    /** Tags an edit (9002) must send back unchanged (all but GroupAdminFrames.NOT_KEPT). */
    val kept: List<List<String>> = emptyList(),
    /** The wide picture over the group's page; most groups have none. */
    val banner: String = "",
) {
    /** The picture, https only. */
    val pictureUrl: String? get() = https(picture)
    val bannerUrl: String? get() = https(banner)

    private fun https(url: String): String? = url.takeIf { it.lowercase().startsWith("https://") }

    companion object {
        const val MAX_NAME_LENGTH = 100

        /**
         * A group name as shown and written to the 10009: control and
         * invisible format characters (line breaks, bidi overrides) removed,
         * trimmed, and cut to [MAX_NAME_LENGTH] characters.
         */
        fun cleanName(raw: String?): String {
            val kept = raw.orEmpty().filterNot { Character.isISOControl(it) || Character.getType(it) == Character.FORMAT.toInt() }.trim()
            if (kept.codePointCount(0, kept.length) <= MAX_NAME_LENGTH) return kept
            return kept.substring(0, kept.offsetByCodePoints(0, MAX_NAME_LENGTH)).trim()
        }

        /** The 39000's fields. A 39000 for another group (its `d` differs) is null. */
        fun from(event: GroupWireEvent, ref: GroupRef): GroupInfo? {
            if (event.kind != GroupKinds.METADATA || event.firstTagValue("d") != ref.groupId) return null
            val name = cleanName(event.firstTagValue("name"))
            return GroupInfo(
                ref = ref,
                name = name.ifEmpty { ref.groupId },
                picture = event.firstTagValue("picture").orEmpty(),
                about = event.firstTagValue("about").orEmpty(),
                isPrivate = event.tags.any { it.firstOrNull() == "private" },
                isClosed = event.tags.any { it.firstOrNull() == "closed" },
                kept = event.tags.filter { it.isNotEmpty() && it[0] !in GroupAdminFrames.NOT_KEPT },
                banner = event.firstTagValue("banner").orEmpty(),
            )
        }
    }
}

/** One person in a 39001 (admins, with roles) or 39002 (members). */
data class GroupMember(val pubkey: String, val roles: List<String>) {
    companion object {
        /**
         * `["p", <pubkey>, <role>, <role>…]` from a 39001 or 39002. Tags that
         * don't name a 64-hex pubkey are skipped; a pubkey listed twice is kept once.
         */
        fun list(event: GroupWireEvent, ref: GroupRef): List<GroupMember>? {
            if (event.kind != GroupKinds.ADMINS && event.kind != GroupKinds.MEMBERS) return null
            if (event.firstTagValue("d") != ref.groupId) return null
            val seen = HashSet<String>()
            return event.tags.filter { it.size >= 2 && it[0] == "p" }.mapNotNull { tag ->
                val pubkey = tag[1].lowercase()
                if (!GroupWireEvent.isHex64(pubkey) || !seen.add(pubkey)) null
                else GroupMember(pubkey, tag.drop(2).filter { it.isNotEmpty() })
            }
        }
    }
}

/** A chat message (kind 9) in one group. */
data class GroupMessage(
    val id: String,
    val senderPubkey: String,
    val content: String,
    val createdAt: Long,
    val kind: Int,
    val isFromMe: Boolean,
    /** Its NIP-92 `imeta` photos and videos, so a link with no file extension still shows as one (chat UX item 1). */
    val media: List<GroupImeta> = emptyList(),
    /** The id of the message this one replies to (GroupReply: a `q`, or an `e` marked reply); null for none. */
    val replyTo: String? = null,
    /** Its custom emoji (MessageEmoji). */
    val emoji: List<com.nostrvault.service.CustomEmoji> = emptyList(),
) {
    companion object {
        /**
         * A message of [ref]'s group: its `h` must be the group id. Kinds other
         * than chat (9) are not shown in v1 (threads, 11/12, are out of scope).
         */
        fun from(event: GroupWireEvent, ref: GroupRef, me: String): GroupMessage? {
            if (event.kind != GroupKinds.CHAT || event.firstTagValue("h") != ref.groupId) return null
            val replyTo = GroupReply.parentId(event.tags)
            return GroupMessage(
                id = event.id,
                senderPubkey = event.pubkey,
                content = com.nostrvault.data.model.MessageLinks.withoutReplyCode(event.content, replyTo),
                createdAt = event.createdAt,
                kind = event.kind,
                isFromMe = me.isNotEmpty() && event.pubkey == me.lowercase(),
                media = GroupImeta.list(event.tags),
                replyTo = replyTo,
                emoji = com.nostrvault.data.model.MessageEmoji.of(event.content, event.tags),
            )
        }
    }
}

/**
 * One NIP-92 `imeta` tag of a message that names a photo or video: its link, whether it is a video, its
 * width ÷ height from `dim` (null when absent or bad) and a video's poster (`image`, or the older `thumb`).
 */
data class GroupImeta(
    val url: String,
    val isVideo: Boolean,
    val ratio: Float? = null,
    val poster: String? = null,
) {
    /** imeta size and small copy, for the media engine's chat rules (MediaPolicy). Not part of equality. */
    var hint: com.nostrvault.data.model.MediaHint? = null
        internal set

    companion object {
        private const val MAX = 20

        /**
         * The `["imeta", "url <link>", "m <mime>", …]` tags whose mime is an image or video type and whose link is
         * http(s). Others (audio, no mime, no url) are left out: the message's text shows them as it would anyway.
         */
        fun list(tags: List<List<String>>): List<GroupImeta> = tags.asSequence()
            .filter { it.firstOrNull() == "imeta" }
            .mapNotNull { tag ->
                val fields = tag.drop(1).mapNotNull { f -> f.indexOf(' ').takeIf { it > 0 }?.let { f.substring(0, it) to f.substring(it + 1).trim() } }
                val url = fields.firstOrNull { it.first == "url" }?.second ?: return@mapNotNull null
                val mime = fields.firstOrNull { it.first == "m" }?.second?.lowercase() ?: return@mapNotNull null
                val lower = url.lowercase()
                if (!lower.startsWith("https://") && !lower.startsWith("http://")) return@mapNotNull null
                val ratio = fields.firstOrNull { it.first == "dim" }?.second?.let(::dimRatio)
                val poster = (fields.firstOrNull { it.first == "image" } ?: fields.firstOrNull { it.first == "thumb" })
                    ?.second?.takeIf { it.lowercase().startsWith("https://") || it.lowercase().startsWith("http://") }
                when {
                    mime.startsWith("image/") -> GroupImeta(url, isVideo = false, ratio = ratio).apply { hint = com.nostrvault.data.model.MediaHint.of(listOf(tag), url) }
                    mime.startsWith("video/") -> GroupImeta(url, isVideo = true, ratio = ratio, poster = poster)
                    else -> null
                }
            }
            .distinctBy { it.url }
            .take(MAX)
            .toList()

        /** `<w>x<h>` as width ÷ height, or null when either side is missing or not positive. */
        internal fun dimRatio(dim: String): Float? {
            val parts = dim.split('x', 'X')
            if (parts.size != 2) return null
            val w = parts[0].trim().toFloatOrNull() ?: return null
            val h = parts[1].trim().toFloatOrNull() ?: return null
            return if (w > 0f && h > 0f && w.isFinite() && h.isFinite()) w / h else null
        }
    }
}

/**
 * The messages of one group, oldest first, each id once. Events can arrive
 * from the history REQ and live, twice, and out of order. Not thread-safe:
 * one owner mutates it.
 */
class GroupTimeline {
    private val list = ArrayList<GroupMessage>()
    private val ids = HashSet<String>()

    val messages: List<GroupMessage> get() = list.toList()

    /** Adds [message]; false when it was already there. */
    fun insert(message: GroupMessage): Boolean {
        if (!ids.add(message.id)) return false
        // A history comes newest first: a scan from the end walked the whole
        // list for each one (n² on a group's load). Binary search; ids are
        // unique, so no two messages compare equal.
        val at = list.binarySearch { compare(it, message) }
        list.add(if (at >= 0) at + 1 else -(at + 1), message)
        return true
    }

    operator fun contains(id: String): Boolean = id in ids

    /** Takes [id] out (an admin deleted it); false when it wasn't there. */
    fun remove(id: String): Boolean {
        if (!ids.remove(id)) return false
        list.removeAll { it.id == id }
        return true
    }

    private fun compare(a: GroupMessage, b: GroupMessage): Int =
        if (a.createdAt != b.createdAt) a.createdAt.compareTo(b.createdAt) else a.id.compareTo(b.id)
}
