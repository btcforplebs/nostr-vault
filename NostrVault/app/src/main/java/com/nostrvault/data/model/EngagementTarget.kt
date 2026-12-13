package com.nostrvault.data.model

/**
 * Which note a reaction, repost or zap receipt is for (iOS EngagementTarget).
 *
 * A relay answers `#e: [id]` with every event that names `id` in any `e`
 * tag, and older clients copy the note's own `e` tags into a reaction, so
 * an event must be counted on its target only, or a note shows its root's
 * or a reply's reactions.
 */
object EngagementTarget {
    /** For a reaction (7) the last `e` tag (NIP-25), for a repost (6) or zap receipt (9735) the first. */
    fun noteId(kind: Int, tags: List<List<String>>): String? {
        val eTags = tags.filter { it.size >= 2 && it[0] == "e" }
        return when (kind) {
            7 -> eTags.lastOrNull()?.get(1)
            6, 9735 -> eTags.firstOrNull()?.get(1)
            else -> null
        }
    }

    /** Whether this event counts on [noteId]. */
    fun isFor(noteId: String, kind: Int, tags: List<List<String>>): Boolean = noteId(kind, tags) == noteId
}
