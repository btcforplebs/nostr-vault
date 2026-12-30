package com.nostrvault.ui.components

import androidx.compose.runtime.Composable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import com.nostrvault.data.model.FeedThread
import com.nostrvault.data.model.MutedThreadFold

/** Same words on every platform (Logen 2026-12-30). */
const val MUTED_THREAD_TEXT = "Thread contains muted words"

/**
 * Threads opened with Show, by the id of a post in them (a feed card's first
 * post, or the post a "hidden by your mute list" line opens). The thread screen
 * forgets its own when it is left, so the thread folds again.
 */
object RevealedMutedThreads {
    private val ids = mutableStateMapOf<String, Unit>()

    fun isRevealed(id: String): Boolean = id in ids

    fun reveal(id: String) { ids[id] = Unit }

    fun forget(id: String) { ids.remove(id) }
}

/** True inside a thread card opened with Show: its posts draw as posts, not as "Hidden: muted word" lines. */
val LocalMutedThreadShown = compositionLocalOf { false }

/** [thread]'s one row, or null when nothing in it is hidden or Show was tapped. */
@Composable
fun rememberMutedThreadFold(thread: FeedThread): MutedThreadFold? {
    val mutes = rememberFeedMuteCheck()
    if (mutes.isEmpty || RevealedMutedThreads.isRevealed(thread.rootId)) return null
    // A post shown on its own stays shown when a thread grows around it.
    val worded = remember(mutes, thread) { thread.entries.filter { mutes.hidesByWordOnly(it.note) }.map { it.id } }
    if (worded.isEmpty()) return null
    val hidden = worded.filterNotTo(HashSet(), RevealedMutedNotes::isRevealed)
    return remember(thread, hidden) { MutedThreadFold.of(thread) { it.id in hidden } }
}

@Composable
fun MutedThreadRow(onShow: () -> Unit, modifier: Modifier = Modifier) =
    MutedLine(MUTED_THREAD_TEXT, "thread.mutedWords", onShow, modifier)
