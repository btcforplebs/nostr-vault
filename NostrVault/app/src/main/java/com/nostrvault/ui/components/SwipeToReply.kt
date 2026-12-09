package com.nostrvault.ui.components

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.spring
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.scale
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.SecondaryText
import kotlinx.coroutines.launch
import kotlin.math.roundToInt

/**
 * Swipe a chat message left to reply to it (DMs, multi-person DMs and group
 * chats). The row follows the finger up to [SwipeToReplyMath.MAX_DP]; a
 * reply arrow fades in on the right, and passing [SwipeToReplyMath.THRESHOLD_DP]
 * ticks once. Letting go past it calls [onReply], the same as the long-press
 * Reply; the row then springs back. Only a sideways drag is taken, so the
 * chat still scrolls, and taps and long presses still reach the bubble.
 * [onReply] null turns the swipe off (a message not sent yet, or read-only).
 * Apple twin: the swipe on GroupBubble / DM bubbles (Tory).
 */
@Composable
fun SwipeToReply(
    onReply: (() -> Unit)?,
    modifier: Modifier = Modifier,
    content: @Composable () -> Unit,
) {
    if (onReply == null) {
        Box(modifier) { content() }
        return
    }
    val reply by rememberUpdatedState(onReply)
    val haptic = LocalHapticFeedback.current
    val scope = rememberCoroutineScope()
    val density = LocalDensity.current
    val thresholdPx = with(density) { SwipeToReplyMath.THRESHOLD_DP.dp.toPx() }
    val maxPx = with(density) { SwipeToReplyMath.MAX_DP.dp.toPx() }
    val offset = remember { Animatable(0f) }
    var armed by remember { mutableStateOf(false) }

    Box(
        modifier = modifier
            .fillMaxWidth()
            .pointerInput(Unit) {
                detectHorizontalDragGestures(
                    onDragStart = { armed = false },
                    onHorizontalDrag = { change, amount ->
                        val next = SwipeToReplyMath.follow(offset.value, amount, maxPx)
                        if (next != offset.value) change.consume()
                        val past = SwipeToReplyMath.past(next, thresholdPx)
                        if (past && !armed) haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                        armed = past
                        scope.launch { offset.snapTo(next) }
                    },
                    onDragEnd = {
                        if (armed) reply()
                        armed = false
                        scope.launch { offset.animateTo(0f, spring()) }
                    },
                    onDragCancel = {
                        armed = false
                        scope.launch { offset.animateTo(0f, spring()) }
                    },
                )
            },
    ) {
        val progress = SwipeToReplyMath.progress(offset.value, thresholdPx)
        if (progress > 0f) {
            Icon(
                NostrVaultIcons.Reply,
                contentDescription = null,
                tint = SecondaryText,
                modifier = Modifier
                    .align(Alignment.CenterEnd)
                    .padding(end = 8.dp)
                    .size(22.dp)
                    .alpha(progress)
                    .scale(0.6f + 0.4f * progress),
            )
        }
        Box(Modifier.offset { IntOffset(offset.value.roundToInt(), 0) }) { content() }
    }
}

/** The swipe's numbers, apart so a unit test can check them. Offsets are pixels, negative = left. */
object SwipeToReplyMath {
    // Same distances as Apple (SwipeToReply.swift) and web (swipe-reply.js), UX pass 2026-12-09.
    const val THRESHOLD_DP = 56f
    const val MAX_DP = 84f

    /** Where the row sits after a drag of [amount]: left only, never past [maxPx]. */
    fun follow(current: Float, amount: Float, maxPx: Float): Float = (current + amount).coerceIn(-maxPx, 0f)

    /** Past the line where letting go replies. */
    fun past(offset: Float, thresholdPx: Float): Boolean = -offset >= thresholdPx

    /** 0 at rest, 1 at the line: how far the arrow has faded in. */
    fun progress(offset: Float, thresholdPx: Float): Float = if (offset >= 0f) 0f else (-offset / thresholdPx).coerceAtMost(1f)
}
