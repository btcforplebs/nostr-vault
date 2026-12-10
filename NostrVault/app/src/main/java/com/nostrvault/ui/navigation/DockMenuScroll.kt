package com.nostrvault.ui.navigation

import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.gestures.scrollBy
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp

/**
 * A dock menu card that never runs off a short screen: at most [maxHeight]
 * tall, its rows scrolling inside when they don't fit (ten starred feeds,
 * Dashboard and More feeds are ~550 dp of rows; a 640 dp phone has less
 * room than that under the header pill or above the tab). Rows that fit
 * draw exactly as in [DockMenuPanel]. [reverse]: the menu grows up from a
 * tab, so it opens scrolled to its bottom, the rows nearest the finger.
 */
@Composable
internal fun ScrollingDockMenuPanel(
    maxHeight: Dp,
    scroll: ScrollState,
    modifier: Modifier = Modifier,
    reverse: Boolean = false,
    onPanelPlaced: (Rect) -> Unit = {},
    content: @Composable () -> Unit,
) {
    DockMenuPanel(
        modifier
            .heightIn(max = maxHeight.coerceAtLeast(MinMenuHeight))
            .onGloballyPositioned { onPanelPlaced(it.boundsInRoot()) },
    ) {
        Column(
            verticalArrangement = Arrangement.spacedBy(2.dp),
            modifier = Modifier.verticalScroll(scroll, reverseScrolling = reverse),
        ) { content() }
    }
}

/** Never squeeze a menu below a couple of rows, however little room there is. */
private val MinMenuHeight = 120.dp

/**
 * The hold menu's finger never leaves its tab's gesture, so it can't drag the
 * rows: held near the card's top or bottom edge, the rows scroll under it
 * instead, every frame while the menu is open. [fingerAt] is the finger in
 * root coordinates (null before it moves); [panel] the card's bounds there.
 * [scroll] uses reverse scrolling (value 0 = the bottom rows).
 */
@Composable
internal fun DockHoldAutoScroll(open: Boolean, scroll: ScrollState, fingerAt: () -> androidx.compose.ui.geometry.Offset?, panel: () -> Rect) {
    val density = LocalDensity.current
    val edgePx = with(density) { DockMenuAutoScroll.EDGE.toPx() }
    val stepPx = with(density) { DockMenuAutoScroll.MAX_STEP.toPx() }
    val slackPx = with(density) { DockHold.ROW_SLACK_X.toPx() }
    LaunchedEffect(open, scroll) {
        if (!open) return@LaunchedEffect
        while (true) {
            withFrameNanos { }
            if (scroll.maxValue == 0) continue
            val f = fingerAt() ?: continue
            val p = panel()
            if (f.x < p.left - slackPx || f.x > p.right + slackPx) continue
            val step = DockMenuAutoScroll.step(f.y, p.top, p.bottom, edgePx, stepPx)
            // Reverse scrolling: a larger value shows rows nearer the top.
            if (step != 0f) scroll.scrollBy(step)
        }
    }
}

/** The hold menu's edge scroll, apart from Compose so it can be tested. */
internal object DockMenuAutoScroll {
    /** How close to the card's top or bottom edge the finger starts the rows moving. */
    val EDGE = 36.dp

    /** The fastest the rows move, per frame (at the edge or past it). */
    val MAX_STEP = 8.dp

    /**
     * Pixels to scroll this frame: positive shows rows nearer the top (the
     * finger at or above the card's top edge zone), negative rows nearer the
     * bottom (the finger in the bottom edge zone, down to [edgePx] below the
     * card), faster the deeper it is; 0 in between. A finger far below the
     * card (back on the tab) or a card with no height scrolls nothing.
     */
    fun step(fingerY: Float, top: Float, bottom: Float, edgePx: Float, maxStepPx: Float): Float = when {
        bottom - top <= 2 * edgePx || edgePx <= 0f -> 0f
        fingerY < top + edgePx -> maxStepPx * ((top + edgePx - fingerY) / edgePx).coerceAtMost(1f)
        fingerY > bottom - edgePx && fingerY <= bottom + edgePx ->
            -maxStepPx * ((fingerY - (bottom - edgePx)) / edgePx).coerceAtMost(1f)
        else -> 0f
    }
}
