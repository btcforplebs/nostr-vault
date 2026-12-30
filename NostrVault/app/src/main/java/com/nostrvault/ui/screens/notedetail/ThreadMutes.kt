package com.nostrvault.ui.screens

import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.FeedThreadGrouping
import com.nostrvault.data.model.MuteRules
import com.nostrvault.data.model.MutedThreadFold
import com.nostrvault.service.FeedFilterEngine
import com.nostrvault.ui.components.MutedThreadRow
import com.nostrvault.ui.components.RevealedMutedNotes
import com.nostrvault.ui.components.RevealedMutedThreads
import com.nostrvault.ui.components.condensedIndentWidth

/**
 * What the mute list does to an open thread: blocked people, spam and muted
 * hashtags or threads leave it for good; muted words fold into one row with Show
 * ([MutedThreadFold]).
 */
internal class ThreadMutes(
    private val rules: MuteRules,
    private val own: Set<String>,
    private val blocked: Set<String>,
    private val isRevealed: (String) -> Boolean = RevealedMutedNotes::isRevealed,
) {
    /** Never drawn here, whatever Show does. */
    fun leavesOut(note: FeedNote, authorOf: (String) -> String?): Boolean =
        note.isNoise || FeedFilterEngine.mutedBeyondWordsFor(note, rules, own) || FeedFilterEngine.involvesBlocked(note, blocked, authorOf)

    /** Folded for a muted word. A blocked person's post is theirs first: no row stands for it. */
    fun folds(note: FeedNote): Boolean =
        note.pubkey !in blocked && note.pubkey.lowercase() !in own && rules.hidesText(note.content) && !isRevealed(note.id)

    /** Where the row cuts [chain] (oldest first, the post being read last): from there on it is the row. Null: no cut. */
    fun cut(chain: List<FeedNote>): Int? = chain.indexOfFirst(::folds).takeIf { it >= 0 }

    /** The row among the replies under [targetId]. */
    fun fold(targetId: String, replies: List<FeedNote>): MutedThreadFold? =
        if (replies.none(::folds)) null else MutedThreadFold.ofReplies(FeedThreadGrouping.replyTree(targetId, replies), ::folds)
}

/** Whether Show was tapped in this thread, kept until its screen is left. */
internal class ThreadMutedReveal {
    private var shown by mutableStateOf(false)
    private val opened = HashSet<String>()

    /** [chain]: the posts above and the one being read, by id. */
    fun isShown(chain: List<String>): Boolean = shown || chain.any(RevealedMutedThreads::isRevealed)

    /** Keeps a Show tapped on the way in (the feed's card, a hidden parent's line) for as long as the screen is open. */
    fun keep(chain: List<String>) {
        val from = chain.filter(RevealedMutedThreads::isRevealed)
        if (from.isEmpty()) return
        opened += from
        shown = true
    }

    fun show() { shown = true }

    fun leave() = opened.forEach(RevealedMutedThreads::forget)
}

/** The row among a thread's replies, as far in as the first reply it stands for. */
@Composable
internal fun MutedRepliesRow(fold: MutedThreadFold?, onShow: () -> Unit, condensed: Boolean = false) {
    if (fold == null) return
    val modifier = if (condensed) Modifier.padding(start = condensedIndentWidth(fold.depth)).padding(vertical = 4.dp)
    else Modifier.padding(horizontal = ThreadSideInset).padding(start = (16 * (fold.depth - 1).coerceAtLeast(0)).dp, bottom = 12.dp)
    MutedThreadRow(onShow, modifier)
}
