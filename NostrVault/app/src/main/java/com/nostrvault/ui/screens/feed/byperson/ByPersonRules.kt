package com.nostrvault.ui.screens.feed.byperson

import com.nostrvault.data.model.FeedNote

/**
 * The By person feed's rules, kept pure so they can be tested and so the
 * Apple (`ByPersonModel`) and web twins can match them exactly:
 *
 * - Notes: kind 1 by the people you follow, top level only (no replies),
 *   from the last [WINDOW_SEC] seconds, read once from the phone's local
 *   feed cache (the relay the Following feed already reads).
 * - Reposts (issue #3977): with the feed's Reposts toggle on, a repost sits
 *   under the person who reposted it ([FeedNote.publisher]), not the
 *   original author, and counts like a note. Off, none show.
 * - New: a note newer than the time you last opened that person here. Never
 *   opened: every note in the window is new.
 * - Rows: every followed person with a note in the window, newest activity
 *   first. Someone already read stays listed with no new count, so you can go
 *   back to them (user feedback f278dac8, Logen 2026-12-11), as on Apple.
 * - Opening a person marks them seen up to their newest note's created_at
 *   (the note's time, not the phone clock, so a skewed clock can't hide or
 *   repeat notes).
 * - Their notes in Threaded View (Following's layout, Logen 2026-12-10
 *   fa5006a0) take their replies too, so each sits under the start of its
 *   conversation as in Following. Replies never count as new.
 */
object ByPersonRules {
    /** How far back the one read reaches: a week. */
    const val WINDOW_SEC = 7 * 24 * 60 * 60L

    /** One read, at most this many notes. */
    const val LIMIT = 1000

    /** Counts above this show as "99+". */
    const val COUNT_CAP = 99

    data class Row(
        val pubkey: String,
        val newCount: Int,
        val latest: FeedNote,
    )

    /** A note this feed counts: a top-level kind 1, or with [reposts] a repost. */
    fun counts(note: FeedNote, reposts: Boolean = false): Boolean =
        (note.kind == 1 && !note.isReply && note.repostedBy == null) || (reposts && note.kind == 6)

    /** A note the reads keep: any kind 1 of theirs, replies too (for Threaded View), and with [reposts] their reposts. */
    fun kept(note: FeedNote, reposts: Boolean = false): Boolean =
        (note.kind == 1 && note.repostedBy == null) || (reposts && note.kind == 6)

    /** Whose row a note sits under: the reposter for a repost, else its author. */
    fun owner(note: FeedNote): String = note.publisher

    /** Seconds since epoch of a note. */
    fun createdSec(note: FeedNote): Long = note.createdAt.time / 1000

    /**
     * The rows for [notes] by [follows], given [lastSeen] (pubkey -> seconds).
     * Everyone with a counted note, newest activity first; read people stay with [Row.newCount] 0.
     */
    fun rows(notes: List<FeedNote>, follows: Set<String>, lastSeen: Map<String, Long>, reposts: Boolean = false): List<Row> =
        notes.asSequence()
            .filter { owner(it) in follows && counts(it, reposts) }
            .distinctBy { it.id }
            .groupBy { owner(it) }
            .map { (pubkey, theirs) ->
                val seen = lastSeen[pubkey] ?: 0L
                Row(pubkey, theirs.count { createdSec(it) > seen }, newest(theirs))
            }
            .sortedWith(compareByDescending<Row> { createdSec(it.latest) }.thenBy { it.pubkey })

    /** One person's notes, newest first; [withReplies] for Threaded View. */
    fun notesOf(pubkey: String, notes: List<FeedNote>, withReplies: Boolean = false, reposts: Boolean = false): List<FeedNote> =
        notes.filter { owner(it) == pubkey && if (withReplies) kept(it, reposts) else counts(it, reposts) }
            .distinctBy { it.id }
            .sortedWith(compareByDescending<FeedNote> { it.createdAt.time }.thenByDescending { it.id })

    /** What opening [pubkey] stores as seen: their newest note's time, never earlier than before. */
    fun seenAfterOpening(pubkey: String, notes: List<FeedNote>, previous: Long?, reposts: Boolean = false): Long? {
        val newest = notesOf(pubkey, notes, reposts = reposts).firstOrNull()?.let(::createdSec) ?: return previous
        return maxOf(newest, previous ?: 0L)
    }

    /** The newest [LIMIT] of [notes], so a long session can't grow it without end. */
    fun keepNewest(notes: Map<String, FeedNote>): Map<String, FeedNote> =
        if (notes.size <= LIMIT) notes
        else notes.values.sortedByDescending { it.createdAt.time }.take(LIMIT).associateBy { it.id }

    /** "3", or "99+" past the cap. */
    fun countLabel(count: Int): String = if (count > COUNT_CAP) "$COUNT_CAP+" else count.toString()

    /** The row's one-line preview: whitespace folded, trimmed. */
    fun preview(content: String): String =
        content.replace(Regex("\\s+"), " ").trim().ifEmpty { "Media" }

    /** A row's preview: a repost says so, with the reposted text when it carries it. */
    fun preview(note: FeedNote): String {
        if (note.kind != 6) return preview(note.content)
        val text = note.content.replace(Regex("\\s+"), " ").trim()
        return if (text.isEmpty()) "Reposted a note" else "Reposted: $text"
    }

    private fun newest(notes: List<FeedNote>): FeedNote =
        notes.maxWith(compareBy<FeedNote> { it.createdAt.time }.thenBy { it.id })
}
