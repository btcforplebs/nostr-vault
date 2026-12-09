package com.nostrvault.ui.notification

import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * Where the Messages tab is on screen, in root coordinates: the return pill
 * points here when only DMs and group messages came in ([com.nostrvault.data.model.ReturnSummary.onlyMessages]).
 * Null while the tab bar is folded or gone. Apple twin: `messagesAnchor` (#3183).
 */
object MessagesAnchor {
    private val _frame = MutableStateFlow<Rect?>(null)
    val frame: StateFlow<Rect?> = _frame.asStateFlow()

    internal fun set(frame: Rect?) {
        // Zero-size while the tab is still being laid out.
        _frame.value = frame?.takeIf { it.width > 0f && it.height > 0f }
    }
}

/** Marks this as the Messages tab the return pill points at for messages. */
@Composable
fun Modifier.messagesAnchor(): Modifier {
    DisposableEffect(Unit) { onDispose { MessagesAnchor.set(null) } }
    return onGloballyPositioned { MessagesAnchor.set(it.boundsInRoot()) }
}
