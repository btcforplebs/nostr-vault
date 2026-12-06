package com.nostrvault.ui.components

import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.focus.FocusManager
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.SoftwareKeyboardController
import androidx.compose.ui.unit.dp

/**
 * Dragging a chat's list down (toward older messages) lowers the keyboard, the closest Android has to iOS's
 * interactive dismiss (group chat UX item 5, RESEARCH/NV_GROUP_CHAT_UX_2026_12_05.md). Only a finger drag
 * counts, not a fling or the list scrolling itself, and only once it has gone [DragHide.THRESHOLD_DP] down,
 * so a tap or a sideways wobble keeps the keyboard. Tap the box to type again. Apple twin:
 * `.scrollDismissesKeyboard(.interactively)`.
 */
fun Modifier.hideKeyboardOnDragDown(): Modifier = composed {
    val keyboard = LocalSoftwareKeyboardController.current
    val focus = LocalFocusManager.current
    val threshold = with(LocalDensity.current) { DragHide.THRESHOLD_DP.dp.toPx() }
    val connection = remember(keyboard, focus, threshold) { DragHide(threshold, keyboard, focus) }
    nestedScroll(connection)
}

internal class DragHide(
    private val threshold: Float,
    private val keyboard: SoftwareKeyboardController?,
    private val focus: FocusManager,
) : NestedScrollConnection {
    private var pulled = 0f

    override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset {
        if (source != NestedScrollSource.UserInput) return Offset.Zero
        pulled = DragHide.next(pulled, available.y)
        if (pulled >= threshold) {
            pulled = 0f
            keyboard?.hide()
            focus.clearFocus()
        }
        return Offset.Zero
    }

    companion object {
        const val THRESHOLD_DP = 24

        /** The downward pull so far after a drag of [dy] (positive = finger moving down); any upward drag starts over. */
        fun next(pulled: Float, dy: Float): Float = if (dy > 0f) pulled + dy else 0f
    }
}
