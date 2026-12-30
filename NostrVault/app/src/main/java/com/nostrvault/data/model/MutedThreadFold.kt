package com.nostrvault.data.model

/**
 * The one row that stands for what muted words hide in a conversation (Logen
 * 2026-12-30): the whole thread when its first post holds one, else the replies
 * that do and every answer under them, in one row where the first of them would
 * be. Pure, so the rules are pinned by unit tests. Muted people never get here:
 * they are left out before a thread is built, so Show can't bring one back.
 */
class MutedThreadFold private constructor(
    /** The whole thread is the row: its first post is hidden. */
    val whole: Boolean,
    /** Every post behind the row. */
    val hidden: Set<String>,
    /** How deep the first hidden reply sits. */
    val depth: Int,
    /** The readable replies below the first hidden one, in the whole reading order. */
    private val below: Set<String>,
) {
    /** Where the row goes among [shown], the reply ids on screen in reading order; [shown]'s size is after the last. */
    fun rowIndex(shown: List<String>): Int = shown.indexOfFirst { it in below }.let { if (it < 0) shown.size else it }

    companion object {
        /** [thread]'s row, or null when it needs none. A post alone is no thread: it keeps its own line. */
        fun of(thread: FeedThread, hides: (FeedNote) -> Boolean): MutedThreadFold? {
            if (thread.entries.size < 2) return null
            if (thread.root?.let(hides) == true) {
                return MutedThreadFold(whole = true, hidden = thread.entries.mapTo(HashSet()) { it.id }, depth = 0, below = emptySet())
            }
            return ofReplies(thread.replies, hides)
        }

        /** The row among [replies], which are in reading order: every answer comes after what it answers. */
        fun ofReplies(replies: List<FeedThreadEntry>, hides: (FeedNote) -> Boolean): MutedThreadFold? {
            val hidden = HashSet<String>()
            val below = HashSet<String>()
            var depth = 0
            for (entry in replies) {
                if (entry.note.parentEventId in hidden || hides(entry.note)) {
                    if (hidden.isEmpty()) depth = entry.depth
                    hidden += entry.id
                } else if (hidden.isNotEmpty()) {
                    below += entry.id
                }
            }
            return if (hidden.isEmpty()) null else MutedThreadFold(whole = false, hidden, depth, below)
        }
    }
}
