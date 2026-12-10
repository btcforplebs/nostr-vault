package com.nostrvault.ui.screens

import com.nostrvault.data.model.QueuedMediaPost

/**
 * Where one attachment's upload stands. Uploads start the moment a photo is
 * picked ([ComposeNoteUploads]); Post waits only on the ones not finished.
 */
sealed interface ComposeNoteUpload {
    /** Picked, waiting its turn (uploads go one at a time, in picked order). */
    data object Waiting : ComposeNoteUpload

    /** A video being made smaller before it goes up; [progress] is 0..1. */
    data class Compressing(val progress: Float) : ComposeNoteUpload

    /** Sending; [progress] is 0..1. */
    data class Sending(val progress: Float) : ComposeNoteUpload

    /**
     * Finished. [media] has a null url when no outside server took it: it is
     * then on this device only and the post waits in the queue, as before.
     * [unreachable] is what was tried in that case.
     */
    data class Done(
        val media: QueuedMediaPost.Media,
        val unreachable: List<String> = emptyList(),
        /**
         * Before this pick, the owner's vault or any server a delete would
         * reach already held this blob (an earlier post from any device), or
         * could not say. Such a blob is never deleted when the photo is
         * removed: another note may show it.
         */
        val preExisting: Boolean = true,
        /**
         * Hex key of the account that signed the upload. Post uploads again
         * under the account it posts as when this differs, so one account's
         * note never carries a link another account put up (Logen 2026-11-01).
         * Null when nothing was signed for it.
         */
        val signer: String? = null,
    ) : ComposeNoteUpload

    /** Could not even be saved here; Post tries it once more. */
    data class Failed(val message: String) : ComposeNoteUpload

    val finished: Boolean get() = this is Done || this is Failed
}

/** True when [hex]'s account signed this upload. */
internal fun ComposeNoteUpload.Done.signedBy(hex: String): Boolean =
    signer != null && signer.equals(hex, ignoreCase = true)

/** Post must upload this again as [lockedHex]: another account signed it. */
internal fun ComposeNoteUpload.Done.needsReupload(lockedHex: String): Boolean =
    media.url != null && !signedBy(lockedHex)

/**
 * The note being written: its text, its photos, each photo's upload, and
 * where in the text each photo was picked. One model, so the editor, the
 * preview and Post all read the same thing.
 *
 * A photo picked with the cursor inside the text is placed: its link goes in
 * at that spot once its upload lands, and edits before it move the spot
 * along. A photo picked with the cursor at the end (or no cursor) is not
 * placed, and its link goes at the end of the note, as it always has.
 */
data class ComposeNoteDraft(
    val text: String = "",
    val attachments: List<Attachment> = emptyList(),
    val uploads: Map<String, ComposeNoteUpload> = emptyMap(),
    /** Attachment id to the text offset its link goes in at, until it does. */
    val anchors: Map<String, Int> = emptyMap(),
) {
    fun upload(id: String): ComposeNoteUpload? = uploads[id]

    /** Photos still uploading (or waiting to): what Post waits on. */
    val unfinished: Int get() = attachments.count { it.hostedUrl == null && uploads[it.id]?.finished != true }

    /** The hosted link of [attachment], once there is one. */
    fun hostedUrl(attachment: Attachment): String? =
        attachment.hostedUrl ?: (uploads[attachment.id] as? ComposeNoteUpload.Done)?.media?.url

    /**
     * The link to take out of the text when [id] is removed: its uploaded
     * link, unless another photo still in the note has the same one (the same
     * picture picked twice shares a link). Media picked from the relay was
     * never placed, so nothing is taken out for it.
     */
    fun linkToRemove(id: String): String? {
        val removed = attachments.firstOrNull { it.id == id } ?: return null
        val url = hostedUrl(removed) ?: return null
        // Relay media is placed only by a reorder (see [move]); a link it was not placed by stays.
        if (removed.hostedUrl != null && !text.contains(url)) return null
        return url.takeIf { attachments.none { it.id != id && hostedUrl(it) == url } }
    }

    /**
     * Each attachment's slot, in [attachments] order: where its link is in the
     * text, else the spot its link goes in at once it lands, else null (it
     * goes at the end). The same link picked twice takes its occurrences in turn.
     */
    private fun slotPositions(): List<Slot?> {
        // Longest links first, each match whole (ending at a space or the end)
        // and never inside one already taken: a link that is the start of
        // another (a vault blob's bare link and the same blob's ".mp4" upload)
        // must not claim the other's spot (Tron, web #3476).
        val taken = mutableListOf<IntRange>()
        val linkAt = arrayOfNulls<Int>(attachments.size)
        attachments.indices.sortedByDescending { hostedUrl(attachments[it])?.length ?: -1 }.forEach { i ->
            val url = hostedUrl(attachments[i]) ?: return@forEach
            linkAt[i] = wholeLinkAt(url, taken)?.also { taken += it until it + url.length }
        }
        return attachments.mapIndexed { i, a ->
            when {
                linkAt[i] != null -> Slot(linkAt[i]!!, isLink = true)
                anchors[a.id] != null -> Slot(anchors.getValue(a.id), isLink = false)
                else -> null
            }
        }
    }

    /** The first place [url] stands whole in the text, outside [taken]; null when nowhere. */
    private fun wholeLinkAt(url: String, taken: List<IntRange>): Int? {
        var from = 0
        while (true) {
            val at = text.indexOf(url, from)
            if (at < 0) return null
            val end = at + url.length
            val whole = end == text.length || text[end].isWhitespace()
            if (whole && taken.none { at in it || (end - 1) in it }) return at
            from = at + 1
        }
    }

    /** A slot: a spot in the text, holding a link or waiting for one. */
    private data class Slot(val at: Int, val isLink: Boolean)

    /**
     * Indexes into [attachments] in post order. A spot still waiting for its
     * link sorts before a link at the same offset, because its link goes in
     * there, in front; spots that tie keep the strip's order.
     */
    private fun slotOrder(positions: List<Slot?>): List<Int> =
        attachments.indices.sortedWith(
            compareBy<Int>({ positions[it]?.at ?: Int.MAX_VALUE }, { if (positions[it]?.isLink == true) 1 else 0 }),
        )

    /**
     * The attachments in the order they post: placed ones by where they sit
     * in the text, then the rest, which go at the end in strip order. The
     * strip shows this, so it never shows an order that will not post.
     */
    fun inPostOrder(): List<Attachment> = slotOrder(slotPositions()).map { attachments[it] }

    /** What a reorder leaves: the text, the strip, and the spots still waiting for a link. */
    data class Reordered(val text: String, val attachments: List<Attachment>, val anchors: Map<String, Int>)

    /**
     * Moves the tile at [from] to [to] (both in post order). Each attachment
     * owns one slot; the move changes which one owns which, and the words
     * around the slots stay where they are. A slot whose new owner has a link
     * gets it; one whose owner is still uploading keeps the spot for it.
     */
    fun move(from: Int, to: Int): Reordered {
        val positions = slotPositions()
        val order = slotOrder(positions)
        val sorted = order.map { attachments[it] }
        val keptAnchors = anchors.filterKeys { id -> attachments.any { it.id == id } }
        if (from !in sorted.indices || to !in sorted.indices || from == to) return Reordered(text, sorted, keptAnchors)
        val slots = order.map { positions[it] }
        val owners = sorted.toMutableList().apply { add(to, removeAt(from)) }
        val placed = slots.count { it != null }
        val at = IntArray(placed) { slots[it]!!.at }
        var out = text
        // 1. Every placed link comes out, last first, leaving a bare spot.
        for (k in placed - 1 downTo 0) {
            if (!slots[k]!!.isLink) continue
            val (start, end) = linkLine(out, at[k], hostedUrl(sorted[k])!!)
            out = out.removeRange(start, end)
            for (j in 0 until placed) {
                at[j] = when {
                    at[j] <= start -> at[j]
                    at[j] >= end -> at[j] - (end - start)
                    else -> start
                }
            }
        }
        // 2. Each spot gets its new owner's link, or waits for it.
        val newAnchors = mutableMapOf<String, Int>()
        for (k in 0 until placed) {
            val owner = owners[k]
            val url = hostedUrl(owner)
            if (url == null) {
                newAnchors[owner.id] = at[k]
                continue
            }
            val (next, start, length) = insertLink(out, at[k], url)
            out = next
            for (j in k + 1 until placed) if (at[j] >= start) at[j] += length
        }
        return Reordered(out, owners, newAnchors)
    }

    /**
     * Puts [url], [id]'s link, in at its spot. Other spots at that same offset
     * whose tiles come later in the strip move past it, so photos picked
     * together at one spot read in strip order. Null when [id] has no spot.
     */
    fun place(id: String, url: String): Pair<String, Map<String, Int>>? {
        val spot = anchors[id] ?: return null
        val (out, start, length) = insertLink(text, spot, url)
        val rank = attachments.indexOfFirst { it.id == id }
        val moved = (anchors - id).mapValues { (other, o) ->
            val after = o > start || (o == start && attachments.indexOfFirst { it.id == other } > rank)
            if (after) o + length else o
        }
        return out to moved
    }

    /**
     * Blobs this composer put on the outside servers that nothing will use:
     * finished uploads, not already in the vault before they were picked,
     * whose link is not in [keptText] (a saved draft keeps its links). What
     * closing without posting deletes, best effort, so a photo picked and
     * dropped does not stay public.
     */
    fun unusedUploads(keptText: String, activeHex: String): List<QueuedMediaPost.Media> =
        attachments.mapNotNull {
            (uploads[it.id] as? ComposeNoteUpload.Done)?.takeIf { d -> !d.preExisting && d.signedBy(activeHex) }?.media
        }
            .filter { it.url != null && !keptText.contains(it.url) }
            .distinctBy { it.url }

    /**
     * The blob to delete when [id] is removed: its own fresh upload, unless
     * another photo still uses it. Only the account that uploaded it can sign
     * the delete, so nothing is deleted while another account is active.
     */
    fun uploadToDelete(id: String, activeHex: String): QueuedMediaPost.Media? {
        val done = uploads[id] as? ComposeNoteUpload.Done ?: return null
        val url = done.media.url ?: return null
        if (done.preExisting || !done.signedBy(activeHex)) return null
        return done.media.takeIf { attachments.none { it.id != id && hostedUrl(it) == url } }
    }

    /**
     * The note's body as it would post now: the text, then the links of the
     * photos that are not already in it. Photos still uploading have no link
     * yet and are left out. Used by the preview; publish builds the same
     * thing from the finished uploads.
     */
    fun previewBody(): String = withLinksAtEnd(text.trim(), attachments.mapNotNull { hostedUrl(it) })

    companion object {
        /** A picked photo is placed when the cursor is inside the text, not at its end. */
        fun anchorFor(text: String, caret: Int?): Int? =
            caret?.takeIf { it in 0 until text.length }

        /**
         * Where [offset] in [old] ends up in [new], for one edit found by the
         * longest common prefix and suffix. Text typed exactly at the offset
         * goes after it, so a photo stays where the cursor was when it was
         * picked; an offset inside replaced text moves to the edit's start.
         */
        fun shift(old: String, new: String, offset: Int): Int {
            if (old == new) return offset.coerceIn(0, new.length)
            val max = minOf(old.length, new.length)
            var prefix = 0
            while (prefix < max && old[prefix] == new[prefix]) prefix++
            var suffix = 0
            while (suffix < max - prefix && old[old.length - 1 - suffix] == new[new.length - 1 - suffix]) suffix++
            val oldEnd = old.length - suffix
            return when {
                offset <= prefix -> offset
                offset >= oldEnd -> offset + (new.length - old.length)
                else -> prefix
            }.coerceIn(0, new.length)
        }

        /**
         * [text] with [url] on its own line at [at]. Returns the new text and
         * where the inserted run starts and how long it is, so a cursor after
         * it can move along.
         */
        fun insertLink(text: String, at: Int, url: String): Triple<String, Int, Int> {
            val i = at.coerceIn(0, text.length)
            val before = if (i == 0 || text[i - 1] == '\n') "" else "\n"
            val after = if (i == text.length || text[i] == '\n') "" else "\n"
            val run = before + url + after
            return Triple(text.substring(0, i) + run + text.substring(i), i, run.length)
        }

        /** [text] without the line [insertLink] put [url] on; unchanged when it isn't there. */
        fun removeLink(text: String, url: String): String {
            val i = text.indexOf(url)
            if (i < 0) return text
            val (start, end) = linkLine(text, i, url)
            return text.substring(0, start) + text.substring(end)
        }

        /** The run [removeLink] takes out for [url] at [i]: the link and one line break beside it. */
        private fun linkLine(text: String, i: Int, url: String): Pair<Int, Int> {
            var start = i
            var end = i + url.length
            // Take one of the line breaks around it, so no blank line is left.
            if (end < text.length && text[end] == '\n') end++
            else if (start > 0 && text[start - 1] == '\n') start--
            return start to end
        }

        /** [text] with [old] swapped for [new], or its line taken out when the re-upload left no link. */
        fun relink(text: String, old: String, new: String?): String =
            if (new != null) text.replace(old, new) else removeLink(text, old)

        /** [body] with each of [urls] not already in it on a new line at the end (the old behaviour). */
        fun withLinksAtEnd(body: String, urls: List<String>): String =
            urls.filterNot { body.contains(it) }.fold(body) { acc, url -> if (acc.isEmpty()) url else "$acc\n$url" }

        /** [body] with the links of [urls] taken out, for the queue, which puts every link at the end itself. */
        fun withoutLinks(body: String, urls: List<String>): String =
            urls.fold(body) { acc, url -> removeLink(acc, url) }.trim()
    }
}
