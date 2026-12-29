package com.nostrvault.data.model.groups

import com.nostrvault.data.model.MessageLinks
import com.nostrvault.ui.screens.groups.GroupChatMedia

/**
 * What a group's page (GroupInfoScreen) shows and offers, picked from what its
 * relay sent. Pure, so JVM tests run it. Apple twin: Models/Groups/GroupPage.swift.
 *
 * - A private group you're not in is its public details only ([isLocked]).
 * - Activity, photos and links come from messages the chat would show as they
 *   are ([GroupWebFold]): someone outside your web waits behind Reveal, and
 *   someone blocked isn't on the page at all.
 */
object GroupPage {
    const val ACTIVITY_ROWS = 3
    const val MEDIA_CELLS = 6
    const val LINK_ROWS = 3
    const val FOLLOW_ROWS = 3

    // ── What you may see ─────────────────────────────────────────────────

    /** Only the public details: a private group you haven't joined. */
    fun isLocked(isMember: Boolean, isPrivate: Boolean): Boolean = !isMember && isPrivate

    /**
     * Whether the page itself reads the chat: a group you haven't joined, once
     * its details say it isn't private. (One you're in is read already.)
     */
    fun readsChat(isMember: Boolean, isPrivate: Boolean?, open: Boolean): Boolean = open && !isMember && isPrivate == false

    // ── Joining ──────────────────────────────────────────────────────────

    /** The buttons for someone not in the group. */
    enum class Offer { JOIN, CODE_OR_REQUEST, WAITING }

    /**
     * One Join for an open group; a code or a request for an invite-only one,
     * and for one whose relay is done without showing its details.
     */
    fun offer(info: GroupInfo?, metadataLoaded: Boolean, requested: Boolean): Offer = when {
        requested -> Offer.WAITING
        info?.isClosed == true || (info == null && metadataLoaded) -> Offer.CODE_OR_REQUEST
        else -> Offer.JOIN
    }

    // ── Messages ─────────────────────────────────────────────────────────

    /** A message taken apart once: its photos, videos and web links, and whether it has words. */
    data class Parts(
        val images: List<String> = emptyList(),
        val videos: List<String> = emptyList(),
        val links: List<String> = emptyList(),
        val hasText: Boolean = false,
    )

    /** A locked file is neither a photo nor a link here, and a bare blob link nobody named isn't listed as a web page. */
    fun parts(m: GroupMessage): Parts {
        val split = GroupChatMedia.parts(m.content, m.media)
        val links = MessageLinks.tokens(split.text).filterIsInstance<MessageLinks.Token.Web>().map { it.url }.filterNot(::isBareBlob).distinct()
        return Parts(split.images, split.videos, links, split.text.isNotEmpty())
    }

    private val BLOB = Regex("^[0-9a-fA-F]{64}$")

    private fun isBareBlob(url: String): Boolean =
        BLOB.matches(url.substringBefore('?').substringBefore('#').trimEnd('/').substringAfterLast('/'))

    data class Activity(
        /** The newest messages that show, newest first. */
        val rows: List<GroupMessage> = emptyList(),
        /** Newer ones from outside your web, newest first: one Reveal row. */
        val held: List<GroupMessage> = emptyList(),
    )

    /** [messages] oldest first, as the timeline keeps them. */
    fun activity(messages: List<GroupMessage>, limit: Int = ACTIVITY_ROWS, fold: (GroupMessage) -> GroupWebFold.Fold): Activity {
        val rows = mutableListOf<GroupMessage>()
        val held = mutableListOf<GroupMessage>()
        for (m in messages.asReversed()) {
            when (fold(m)) {
                GroupWebFold.Fold.SHOWN -> rows += m
                GroupWebFold.Fold.OUTSIDE -> held += m
                GroupWebFold.Fold.BLOCKED -> Unit
            }
            if (rows.size == limit) break
        }
        return Activity(rows, held)
    }

    /** "Photo and message from outside your web", or "4 messages from outside your web". */
    fun heldLabel(held: List<GroupMessage>, parts: (GroupMessage) -> Parts): String {
        val p = held.singleOrNull()?.let(parts) ?: return "${held.size} messages from outside your web"
        return GroupWebFold.label(GroupWebFold.Fold.OUTSIDE, p.hasText, p.images.size, p.videos.size)
    }

    data class Media(val url: String, val isVideo: Boolean, val sender: String, val imeta: GroupImeta? = null)

    /** Every photo and video in [shown] (oldest first), newest first, each once. */
    fun media(shown: List<GroupMessage>, parts: (GroupMessage) -> Parts): List<Media> = shown.asReversed().flatMap { m ->
        val p = parts(m)
        fun of(url: String, video: Boolean) = Media(url, video, m.senderPubkey, m.media.firstOrNull { it.url == url })
        p.images.map { of(it, false) } + p.videos.map { of(it, true) }
    }.distinctBy { it.url }

    data class Link(val url: String, val sender: String, val createdAt: Long)

    /** The newest web links in [shown], each once (its newest post). */
    fun links(shown: List<GroupMessage>, limit: Int = LINK_ROWS, parts: (GroupMessage) -> Parts): List<Link> =
        shown.asReversed().asSequence()
            .flatMap { m -> parts(m).links.asSequence().map { Link(it, m.senderPubkey, m.createdAt) } }
            .distinctBy { it.url }.take(limit).toList()

    /** A link as its row writes it: no scheme, no `www.`, no closing slash. */
    fun shortLink(url: String): String = url.substringAfter("://").removePrefix("www.").removeSuffix("/")

    // ── People ───────────────────────────────────────────────────────────

    data class People(
        val admins: List<GroupMember>,
        /** Members you follow, in your follow list's order. */
        val follows: List<GroupMember>,
        val others: List<GroupMember>,
    ) {
        val count: Int get() = admins.size + follows.size + others.size
    }

    /** Admins first, then who you follow, then everyone else; each person once. */
    fun people(admins: List<GroupMember>?, members: List<GroupMember>?, follows: List<String>): People {
        val top = admins.orEmpty()
        val adminKeys = top.mapTo(HashSet()) { it.pubkey }
        val rest = members.orEmpty().filter { it.pubkey !in adminKeys }
        val byKey = rest.associateBy { it.pubkey }
        val followed = follows.distinct().mapNotNull { byKey[it] }
        val followedKeys = followed.mapTo(HashSet()) { it.pubkey }
        return People(top, followed, rest.filter { it.pubkey !in followedKeys })
    }

    /** An admin's roles, or plain "admin". */
    fun role(admin: GroupMember): String = admin.roles.joinToString(", ").ifEmpty { "admin" }

    /** "Ann, who you follow, is in it", "Ann, Bo and 3 more you follow are in it". */
    fun followsLine(names: List<String>, total: Int): String = when {
        names.size == 1 && total == 1 -> "${names[0]}, who you follow, is in it"
        names.size == 2 && total == 2 -> "${names[0]} and ${names[1]}, who you follow, are in it"
        names.size == 2 && total > 2 -> "${names[0]}, ${names[1]} and ${total - 2} more you follow are in it"
        else -> "$total people you follow are in it"
    }
}
