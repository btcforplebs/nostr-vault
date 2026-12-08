package com.nostrvault.data.model.groups

import com.nostrvault.data.model.TrustGate

/**
 * Which group messages fold behind a Reveal button (Logen 2026-12-08), the
 * Android twin of Apple `GroupWebFold.swift`
 * (RESEARCH/NV_GROUP_WOT_REVEAL_2026_12_08.md).
 *
 * - [Fold.SHOWN]: your own message (sent from this account, or signed by any
 *   of your accounts) and anyone in your web: [TrustGate] on the thread set
 *   (`FeedService.threadTrustSet`), the Live chat's set, the same hops as
 *   every other surface.
 * - [Fold.OUTSIDE]: anyone else. An empty set means the web hasn't loaded,
 *   and it fails closed, as Live chat does.
 * - [Fold.BLOCKED]: a blocked signer. Folds with its own label rather than
 *   vanishing, so the conversation still reads in order.
 * - A folded message shows none of its words, photos, GIFs or videos, and no
 *   avatar picture, until Reveal. Reveal opens that one message only, for as
 *   long as the chat is open.
 */
object GroupWebFold {

    enum class Fold { SHOWN, OUTSIDE, BLOCKED }

    /** The reply strip's line for a parent that is still folded (same words as Apple). */
    const val QUOTE_LINE = "Hidden: from outside your web"

    fun fold(
        message: GroupMessage,
        trusted: Set<String>?,
        blocked: Set<String>,
        own: Set<String>,
        revealed: Set<String>,
    ): Fold {
        if (message.isFromMe || message.id in revealed) return Fold.SHOWN
        val sender = message.senderPubkey.lowercase()
        if (sender in own) return Fold.SHOWN
        if (sender in blocked) return Fold.BLOCKED
        return if (TrustGate.allows(sender, trusted, own)) Fold.SHOWN else Fold.OUTSIDE
    }

    /**
     * "Message from outside your web", "2 photos, video and message from
     * outside your web", "2 videos from someone blocked or muted".
     */
    fun label(fold: Fold, hasText: Boolean, photos: Int, videos: Int): String {
        val parts = buildList {
            if (photos > 0) add(if (photos == 1) "Photo" else "$photos photos")
            if (videos > 0) add(if (videos == 1) "Video" else "$videos videos")
            if (hasText || isEmpty()) add("Message")
        }.mapIndexed { i, w -> if (i == 0) w else w.lowercase() }
        val what = if (parts.size == 1) parts[0] else parts.dropLast(1).joinToString(", ") + " and " + parts.last()
        return if (fold == Fold.BLOCKED) "$what from someone blocked or muted" else "$what from outside your web"
    }

    /**
     * A message's one line outside its chat (the Groups inbox row, the pill,
     * the phone notification): its words when [fold] is SHOWN, otherwise the
     * same label the folded row shows, so nothing folded leaks past Reveal.
     */
    fun outsideLine(fold: Fold, content: String, hasText: Boolean, photos: Int, videos: Int): String =
        if (fold == Fold.SHOWN) content else label(fold, hasText, photos, videos)
}
