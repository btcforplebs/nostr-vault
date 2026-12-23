package com.nostrvault.ui.components

import com.nostrvault.ui.components.CentredScroll.Row
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs

/** A notification's row goes to the middle of its list in one move. */
class CentredScrollTest {
    private val view = 1_000

    /** A list laid out as `LazyColumn` does: only the rows on screen have a place. */
    private class FakeList(val heights: List<Int>, val view: Int, var at: Float) {
        fun top(row: Int) = heights.take(row).sum()
        fun shown() = heights.indices
            .map { Row(it, (top(it) - at).toInt(), heights[it]) }
            .filter { it.offset + it.size > 0 && it.offset < view }
        fun way(row: Int): Float {
            val shown = shown()
            shown.firstOrNull { it.index == row }?.let { return it.offset + it.size / 2f - view / 2f }
            return CentredScroll.guess(row, shown, view / 2f)
        }
        val end get() = (heights.sum() - view).toFloat()
    }

    /** Runs the scroll; [progress] is what the spring says each frame. Returns every place it was at. */
    private fun run(list: FakeList, row: Int, progress: List<Float> = (1..30).map { it / 30f }): List<Float> {
        CentredScroll.startRow(row, list.shown().map { it.index })?.let { list.at = list.top(it).toFloat().coerceIn(0f, list.end) }
        val places = mutableListOf(list.at)
        var before = 0f
        for (now in progress) {
            list.at = (list.at + CentredScroll.step(before, now, list.way(row))).coerceIn(0f, list.end)
            before = maxOf(before, now)
            places += list.at
        }
        return places
    }

    private fun assertOneMoveToTheMiddle(list: FakeList, row: Int, places: List<Float>) {
        val steps = places.zipWithNext { a, b -> b - a }.filter { abs(it) > 1f }
        assertTrue("turned round: $steps", steps.all { it > 0 } || steps.all { it < 0 })
        assertEquals(0f, list.way(row), 1f)
    }

    private val rows = List(60) { 120 + (it * 37) % 90 }

    @Test fun aRowBelowTheScreenIsReachedInOneMove() {
        val list = FakeList(rows, view, at = 0f)
        assertOneMoveToTheMiddle(list, 14, run(list, 14))
    }

    @Test fun aRowAboveTheScreenToo() {
        val list = FakeList(rows, view, at = 3_000f)
        assertOneMoveToTheMiddle(list, 10, run(list, 10))
    }

    @Test fun aRowAlreadyOnScreenNeedsNoRunUp() {
        val list = FakeList(rows, view, at = 1_500f)
        val row = list.shown().last().index
        assertOneMoveToTheMiddle(list, row, run(list, row))
    }

    @Test fun aFarRowStartsNearerAndStillGoesOneWay() {
        val list = FakeList(rows, view, at = 0f)
        assertOneMoveToTheMiddle(list, 45, run(list, 45))
    }

    /** Rows land above it halfway: found by its own key it still ends in the middle. */
    @Test fun rowsLandingAboveOnTheWayDoNotLoseIt() {
        for (keyed in listOf(true, false)) {
            var list = FakeList(rows, view, at = 0f)
            var row = 14
            var before = 0f
            for (now in (1..30).map { it / 30f }) {
                if (now == 0.5f) {
                    // The list keeps what is on screen in place, as LazyColumn does with keys.
                    list = FakeList(listOf(250, 250) + list.heights, view, list.at + 500f)
                    if (keyed) row += 2
                }
                list.at += CentredScroll.step(before, now, list.way(row))
                before = now
            }
            val truly = list.way(16)
            if (keyed) assertEquals(0f, truly, 1f) else assertTrue(abs(truly) > 100f)
        }
    }

    @Test fun theSpringsOvershootIsNotFollowed() {
        val list = FakeList(rows, view, at = 0f)
        val spring = listOf(0.1f, 0.4f, 0.8f, 0.99f, 1.002f, 1.001f, 0.9995f, 1f)
        assertOneMoveToTheMiddle(list, 14, run(list, 14, spring))
    }

    @Test fun aRowNearTheTopStopsAtTheListsEnd() {
        val list = FakeList(rows, view, at = 900f)
        assertEquals(0f, run(list, 0).last(), 0f)
    }

    @Test fun theStartRowIsOnTheSideItComesFrom() {
        val shown = (20..26).toList()
        assertNull(CentredScroll.startRow(26 + CentredScroll.MAX_ROWS, shown))
        assertNull(CentredScroll.startRow(20 - CentredScroll.MAX_ROWS, shown))
        assertEquals(100 - CentredScroll.MAX_ROWS, CentredScroll.startRow(100, shown))
        assertEquals(CentredScroll.MAX_ROWS, CentredScroll.startRow(0, shown))
        assertNull(CentredScroll.startRow(5, emptyList()))
    }
}
