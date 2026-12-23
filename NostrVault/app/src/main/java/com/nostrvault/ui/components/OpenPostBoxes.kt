package com.nostrvault.ui.components

import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.compositionLocalOf

/**
 * The boxes ([HeldMediaBox]) of the post open in a threaded feed, held by the
 * list, above its cards. A card is keyed by its conversation's first note, so
 * a parent that arrives late can give the open post's card a new key: the card
 * is made again on screen, and the post's pictures must keep their boxes.
 * They last until that post is closed. iOS: `holdsMediaShapes`.
 */
internal class OpenPostBoxes {
    private var openId: String? = null
    private var boxes = HashMap<String, HeldMediaBox>()

    /** [id] is the open post now (null: none). Another one, or the same one opened again, starts over. */
    fun opened(id: String?) {
        if (id == openId) return
        openId = id
        boxes = HashMap()
    }

    /** The open post's boxes by link; null for [noteId] when it is not the open one (it may still be closing). */
    fun of(noteId: String, open: String?): HashMap<String, HeldMediaBox>? {
        opened(open)
        return if (noteId == open) boxes else null
    }

    /** Draws an open line's full note with the boxes held here. */
    @Composable
    fun Hold(noteId: String, openNoteId: String?, content: @Composable () -> Unit) {
        CompositionLocalProvider(LocalOpenPostBoxes provides of(noteId, openNoteId), content = content)
    }
}

/** What [rememberHeldMediaBox] asks first; null outside an open line of a threaded feed. */
internal val LocalOpenPostBoxes = compositionLocalOf<HashMap<String, HeldMediaBox>?> { null }

/** One per threaded list. [openNoteId] is read off composition, so a tap doesn't redraw the list for it. */
@Composable
internal fun rememberOpenPostBoxes(openNoteId: () -> String?): OpenPostBoxes {
    val held = remember { OpenPostBoxes() }
    val current = rememberUpdatedState(openNoteId)
    LaunchedEffect(held) { snapshotFlow { current.value() }.collect(held::opened) }
    return held
}
