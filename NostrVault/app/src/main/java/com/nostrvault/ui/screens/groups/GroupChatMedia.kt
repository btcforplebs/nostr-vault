package com.nostrvault.ui.screens.groups

import com.nostrvault.data.model.groups.GroupImeta
import com.nostrvault.data.model.groups.GroupMessage
import com.nostrvault.service.DMFile
import com.nostrvault.ui.components.NostrMentions
import com.nostrvault.ui.screens.dm.DMAttachment

/**
 * What a group bubble draws (group chat UX items 1 and 2, RESEARCH/NV_GROUP_CHAT_UX_2026_12_05.md): its words,
 * photos and videos, with the message's `imeta` tags read so a Blossom link with no extension still shows inline,
 * and whose profiles to load so the sender and the people it names show by name. Pure, so JVM tests run it.
 * Apple twin: GroupChatView's bubble (`DMAttachment.split` + GroupMessage imeta).
 */
internal object GroupChatMedia {
    /** The message split into words, photos and videos, `imeta` links counting by their type. */
    fun parts(text: String, media: List<GroupImeta>): DMAttachment.Parts {
        val parts = DMAttachment.split(text, withVideos = true, typed = typed(media))
        // A locked file pasted into a group is named among the words; a locked audio file keeps its link, which draws as its row.
        if (parts.files.isEmpty()) return parts
        return parts.copy(text = (listOf(parts.text) + parts.files.map { if (DMFile.label(it) == "Audio") it else DMAttachment.fileLine(it) }).filter { it.isNotEmpty() }.joinToString("\n"))
    }

    /** The `imeta` links by type: a video (true) or a photo (false). */
    fun typed(media: List<GroupImeta>): Map<String, Boolean> = media.associate { it.url to it.isVideo }

    private val VIDEO_EXTENSIONS = setOf("mp4", "mov", "webm", "avi", "mkv", "m4v")

    /**
     * A video's link as handed to the full-screen viewer, which tells videos by their extension: one without
     * gets a `#.mp4` fragment (never sent to the server, so the same file loads).
     */
    fun viewerLink(url: String): String {
        val ext = url.substringBefore('#').substringBefore('?').substringAfterLast('/').substringAfterLast('.', "").lowercase()
        return if (ext in VIDEO_EXTENSIONS) url else url.substringBefore('#') + "#.mp4"
    }

    /** The ratio unknown media is drawn at until its first decode lands. */
    const val PLACEHOLDER_RATIO = 4f / 3f

    /**
     * The width and height (dp) a bubble photo or video gets: its own shape ([ratio], width ÷ height), as wide as
     * the bubble allows, and narrower when it would stand taller than [maxHeight], so it is never cropped.
     */
    fun boxSize(maxWidth: Float, maxHeight: Float, ratio: Float?): Pair<Float, Float> {
        val r = ratio?.takeIf { it > 0f && it.isFinite() } ?: PLACEHOLDER_RATIO
        val width = minOf(maxWidth, maxHeight * r)
        return width to width / r
    }

    /** Whose profiles this message needs: its sender (not you) and anyone it mentions. */
    fun profilesFor(message: GroupMessage): List<String> =
        ((if (message.isFromMe) emptyList() else listOf(message.senderPubkey)) +
            NostrMentions.mentionedPubkeys(message.content).map { it.lowercase() }.filter { it.length == 64 })
            .distinct()
}
