package com.nostrvault.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.PointerInputChange
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChange
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.media3.common.Player

/**
 * Swipe sideways on a video to seek (Logen 2026-12-05, plan
 * RESEARCH/NV_VIDEO_CONTROLS_2026_12_05.md):
 *
 * - [VideoSeekMode.Swipe] (rule 1): where nothing pages sideways (Reels, a
 *   diVine, a viewer with one item), a plain horizontal swipe seeks. The axis
 *   is picked the way [ZoomableBox] picks it, so a vertical drag still
 *   closes the viewer or pages the reels.
 * - [VideoSeekMode.HoldThenSlide] (rule 2): in a pager, hold still for
 *   [VideoSwipeSeekRules.HOLD_MS], feel a tick, then slide. A quick swipe
 *   still pages.
 *
 * The seek is relative: the full width is [VideoSwipeSeekRules.FULL_WIDTH_MS]
 * (less for a shorter clip). A pill shows the change and where it lands, and
 * the player seeks on release. Never for a live stream, and the caller turns
 * it off while zoomed (a drag pans). Inline feed tiles never get it.
 */
enum class VideoSeekMode { Swipe, HoldThenSlide }

/** The swipe-seek's sums, kept apart from the gesture so they can be tested. */
internal object VideoSwipeSeekRules {
    /** A swipe across the whole video moves this far, or the whole clip when it is shorter. */
    const val FULL_WIDTH_MS = 90_000L

    /** How long a finger rests before a slide seeks instead of paging. */
    const val HOLD_MS = 300L

    /** Plain swipe where nothing pages; hold, then slide where something does. */
    fun mode(canPage: Boolean): VideoSeekMode = if (canPage) VideoSeekMode.HoldThenSlide else VideoSeekMode.Swipe

    /** How far a drag of [dragPx] across a video [widthPx] wide moves a clip [durationMs] long (0 = not known). */
    fun deltaMs(dragPx: Float, widthPx: Float, durationMs: Long): Long {
        if (widthPx <= 0f) return 0L
        val span = if (durationMs > 0) minOf(FULL_WIDTH_MS, durationMs) else FULL_WIDTH_MS
        return (dragPx / widthPx * span).toLong()
    }

    /** Where the seek lands: never before the start, never past a known end. */
    fun target(startMs: Long, deltaMs: Long, durationMs: Long): Long {
        val t = (startMs.coerceAtLeast(0) + deltaMs).coerceAtLeast(0)
        return if (durationMs > 0) t.coerceAtMost(durationMs) else t
    }

    /** The pill: the change, then where it lands, "+0:12 / 1:03" or "-0:05 / 0:20". */
    fun label(startMs: Long, targetMs: Long): String {
        val change = targetMs - startMs.coerceAtLeast(0)
        val sign = if (change < 0) "-" else "+"
        return "$sign${clock(kotlin.math.abs(change))} / ${clock(targetMs)}"
    }

    private fun clock(ms: Long): String {
        val s = ms.coerceAtLeast(0) / 1000
        return "%d:%02d".format(s / 60, s % 60)
    }
}

/** A swipe-seek in progress, for the pill and the caller (hide a delete bar, keep the rail up). */
@Stable
class VideoSwipeSeekState {
    var active by mutableStateOf(false)
        internal set
    var startMs by mutableLongStateOf(0L)
        internal set
    var targetMs by mutableLongStateOf(0L)
        internal set
}

/**
 * Reads sideways swipes on [player]'s video, per [mode]. [onSeekStart] fires
 * once a seek begins (after the hold, in a pager); [onSeekEnd] after the
 * player seeks on release.
 */
internal fun Modifier.videoSwipeSeek(
    player: Player?,
    mode: VideoSeekMode,
    enabled: Boolean,
    state: VideoSwipeSeekState,
    onSeekStart: () -> Unit = {},
    onSeekEnd: () -> Unit = {},
): Modifier = composed {
    val haptic = LocalHapticFeedback.current
    val currentPlayer by rememberUpdatedState(player)
    val currentStart by rememberUpdatedState(onSeekStart)
    val currentEnd by rememberUpdatedState(onSeekEnd)
    if (!enabled || player == null) return@composed Modifier
    pointerInput(mode) {
        awaitEachGesture {
            val down = awaitFirstDown(requireUnconsumed = false)
            val slop = viewConfiguration.touchSlop
            var travel = Offset.Zero

            when (mode) {
                VideoSeekMode.Swipe -> {
                    var axis: DragAxis? = null
                    while (axis == null) {
                        val event = awaitPointerEvent()
                        val change = event.changes.singleOrNull() ?: return@awaitEachGesture
                        if (!change.pressed || change.isConsumed) return@awaitEachGesture
                        travel += change.positionChange()
                        axis = decideDragAxis(travel, slop)
                    }
                    // Vertical: the viewer's close or the reels' paging has it.
                    if (axis != DragAxis.Horizontal) return@awaitEachGesture
                }
                VideoSeekMode.HoldThenSlide -> {
                    // Moved or lifted inside the hold: a page swipe or a tap, not ours.
                    val gaveUp = withTimeoutOrNull(VideoSwipeSeekRules.HOLD_MS) {
                        while (true) {
                            val event = awaitPointerEvent()
                            val change = event.changes.singleOrNull() ?: return@withTimeoutOrNull true
                            if (!change.pressed || change.isConsumed) return@withTimeoutOrNull true
                            travel += change.positionChange()
                            if (travel.getDistance() > slop) return@withTimeoutOrNull true
                        }
                        @Suppress("UNREACHABLE_CODE")
                        true
                    }
                    if (gaveUp != null) return@awaitEachGesture
                    haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                }
            }

            val p = currentPlayer ?: return@awaitEachGesture
            val durationMs = p.duration.takeIf { it > 0 } ?: 0L
            val startMs = p.currentPosition.coerceAtLeast(0)
            val originX = down.position.x
            state.startMs = startMs
            state.targetMs = startMs
            state.active = true
            currentStart()
            var moved = travel.x != 0f
            fun follow(change: PointerInputChange) {
                val delta = VideoSwipeSeekRules.deltaMs(change.position.x - originX, size.width.toFloat(), durationMs)
                state.targetMs = VideoSwipeSeekRules.target(startMs, delta, durationMs)
            }
            try {
                while (true) {
                    val event = awaitPointerEvent()
                    // Ours now: the pager, the close drag and the tap all stand down.
                    event.changes.forEach { it.consume() }
                    val change = event.changes.firstOrNull { it.id == down.id } ?: break
                    if (change.position.x != change.previousPosition.x) moved = true
                    follow(change)
                    if (!change.pressed) break
                }
                if (moved && state.targetMs != startMs) currentPlayer?.seekTo(state.targetMs)
            } finally {
                state.active = false
                currentEnd()
            }
        }
    }
}

/** The centred "+0:12 / 1:03" pill while a swipe-seek is under way. */
@Composable
internal fun VideoSwipeSeekPill(state: VideoSwipeSeekState, modifier: Modifier = Modifier) {
    if (!state.active) return
    Text(
        text = VideoSwipeSeekRules.label(state.startMs, state.targetMs),
        color = Color.White,
        fontSize = 17.sp,
        fontWeight = FontWeight.SemiBold,
        fontFamily = FontFamily.Monospace,
        modifier = modifier
            .background(Color.Black.copy(alpha = 0.55f), RoundedCornerShape(50))
            .padding(horizontal = 16.dp, vertical = 8.dp),
    )
}
