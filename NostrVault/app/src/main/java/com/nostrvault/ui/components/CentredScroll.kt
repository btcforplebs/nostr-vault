package com.nostrvault.ui.components

import androidx.compose.animation.core.animate
import androidx.compose.foundation.gestures.scrollBy
import androidx.compose.foundation.lazy.LazyListItemInfo
import androidx.compose.foundation.lazy.LazyListLayoutInfo
import androidx.compose.foundation.lazy.LazyListState
import com.nostrvault.ui.theme.Motion

/**
 * Scrolls row [index] to the middle in one move. Rows between here and there
 * have no height until they are laid out, so the way left is worked out again
 * each frame and gets exact as the row comes into view. Scrolling to the row
 * and then to its middle was two moves: it ran up past the row and came back.
 *
 * [key] finds the row should the list change on the way. Under Reduce Motion
 * the list is simply there.
 */
internal suspend fun LazyListState.scrollToCentre(index: Int, key: Any? = null) {
    val start = CentredScroll.startRow(index, layoutInfo.visibleItemsInfo.map { it.index })
    if (Motion.isReduced) {
        if (rowOnScreen(index, key) == null) scrollToItem(index)
        scrollBy(wayToCentre(index, key))
        return
    }
    if (start != null) scrollToItem(start)
    scroll {
        var before = 0f
        // In thousandths: a spring to 1 stops when it is 1% short, which shows on a long way.
        animate(0f, 1_000f, animationSpec = Motion.scrollJump()) { value, _ ->
            val now = value / 1_000f
            scrollBy(CentredScroll.step(before, now, wayToCentre(index, key)))
            before = maxOf(before, now)
        }
    }
}

private fun LazyListState.rowOnScreen(index: Int, key: Any?): LazyListItemInfo? =
    layoutInfo.visibleItemsInfo.firstOrNull { if (key != null) it.key == key else it.index == index }

/** How far row [index]'s middle is from the list's, in px; a guess until it is laid out. */
private fun LazyListState.wayToCentre(index: Int, key: Any?): Float {
    val layout: LazyListLayoutInfo = layoutInfo
    val centre = (layout.viewportStartOffset + layout.viewportEndOffset) / 2f
    rowOnScreen(index, key)?.let { return it.offset + it.size / 2f - centre }
    val rows = layout.visibleItemsInfo.map { CentredScroll.Row(it.index, it.offset, it.size) }
    return CentredScroll.guess(index, rows, centre)
}

/** [scrollToCentre]'s sums, apart from the list so they can be tested. */
internal object CentredScroll {
    data class Row(val index: Int, val offset: Int, val size: Int)

    /** Further than this many rows off, the scroll starts nearer: every row passed has to be laid out. */
    const val MAX_ROWS = 12

    /** The row to start from when [target] is too far from what is [shown]; null to start from here. */
    fun startRow(target: Int, shown: List<Int>): Int? {
        val first = shown.minOrNull() ?: return null
        val last = shown.maxOrNull() ?: return null
        return when {
            target > last + MAX_ROWS -> target - MAX_ROWS
            target < first - MAX_ROWS -> target + MAX_ROWS
            else -> null
        }
    }

    /** The way to a row not laid out yet, taking it and those before it to be as tall as the ones shown. */
    fun guess(target: Int, rows: List<Row>, centre: Float): Float {
        val near = rows.minByOrNull { kotlin.math.abs(it.index - target) } ?: return 0f
        val each = rows.sumOf { it.size }.toFloat() / rows.size
        return near.offset + near.size / 2f + (target - near.index) * each - centre
    }

    /**
     * This frame's part of the way [left], for progress going from [before] to
     * [now] of 1. The last frame takes all that is left, so it always ends in
     * the middle; the spring's small overshoot is not followed.
     */
    fun step(before: Float, now: Float, left: Float): Float = when {
        before >= 1f -> 0f
        now >= 1f -> left
        now <= before -> 0f
        else -> left * (now - before) / (1f - before)
    }
}
