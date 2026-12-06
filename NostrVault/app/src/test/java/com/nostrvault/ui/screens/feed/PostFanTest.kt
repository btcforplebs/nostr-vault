package com.nostrvault.ui.screens.feed

import com.nostrvault.ui.screens.ModeComposerKind
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.sin
import kotlin.math.sqrt

class PostFanTest {
    private val types = PostFanType.entries
    private val n = types.size
    private val min = 64f
    private val max = 208f + 64f

    /** A finger [r] px from the button's centre at [deg] (90 = up, 180 = left). */
    private fun at(deg: Double, r: Float): Pair<Float, Float> {
        val rad = deg * PI / 180
        return (r * cos(rad)).toFloat() to (-r * sin(rad)).toFloat()
    }

    private fun pickAt(deg: Double, r: Float = 208f): PostFanType? {
        val (dx, dy) = at(deg, r)
        return PostFan.pick(dx, dy, n, min, max)?.let { types[it] }
    }

    @Test fun noteIsFirstAndSitsStraightUp() {
        assertEquals(PostFanType.NOTE, types.first())
        assertEquals(90.0, PostFan.angleDeg(0, n), 0.0)
        assertEquals(PostFanType.NOTE, pickAt(90.0))
    }

    @Test fun aSwipeStraightUpLandsOnNote() {
        assertEquals(PostFanType.NOTE, PostFan.pick(0f, -120f, n, min, max)?.let { types[it] })
    }

    @Test fun lastTypeSitsStraightLeft() {
        assertEquals(180.0, PostFan.angleDeg(n - 1, n), 0.0)
        assertEquals(types.last(), pickAt(180.0))
    }

    @Test fun everyItemPicksItself() {
        for (i in 0 until n) assertEquals(types[i], pickAt(PostFan.angleDeg(i, n)))
    }

    @Test fun eachItemOwnsHalfAStepEitherSide() {
        val step = 90.0 / (n - 1)
        for (i in 1 until n - 1) {
            val a = PostFan.angleDeg(i, n)
            assertEquals(types[i], pickAt(a - step * 0.45))
            assertEquals(types[i], pickAt(a + step * 0.45))
        }
    }

    @Test fun onTheButtonPicksNothing() {
        assertNull(PostFan.pick(0f, 0f, n, min, max))
        assertNull(PostFan.pick(-40f, -20f, n, min, max))
    }

    @Test fun farPastTheRingPicksNothing() {
        assertNull(pickAt(120.0, max + 1f))
    }

    @Test fun downOrRightPicksNothing() {
        assertNull(pickAt(0.0))
        assertNull(pickAt(270.0))
        assertNull(pickAt(45.0))
        assertNull(pickAt(225.0))
    }

    @Test fun aLittlePastEitherEndStillPicksTheEnd() {
        assertEquals(PostFanType.NOTE, pickAt(75.0))
        assertEquals(types.last(), pickAt(195.0))
    }

    @Test fun angleOfWrapsBelowTheLeftEdge() {
        // A little below straight left reads as 190, not -170.
        val (dx, dy) = at(190.0, 100f)
        assertEquals(190.0, PostFan.angleOf(dx, dy), 0.01)
    }

    @Test fun itemsDoNotOverlapOnTheRing() {
        val r = PostFan.RADIUS.value
        for (i in 0 until n - 1) {
            val a = PostFan.position(i, n, r)
            val b = PostFan.position(i + 1, n, r)
            val d = sqrt((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y))
            assertTrue("items $i and ${i + 1} are $d dp apart", d >= PostFan.ITEM.value + 6f)
        }
    }

    @Test fun positionsGoUpThenLeft() {
        val r = 100f
        val first = PostFan.position(0, n, r)
        val last = PostFan.position(n - 1, n, r)
        assertEquals(0f, first.x, 0.01f)
        assertEquals(-100f, first.y, 0.01f)
        assertEquals(-100f, last.x, 0.01f)
        assertEquals(0f, last.y, 0.01f)
    }

    @Test fun fanOrderMatchesApple() {
        assertEquals(
            listOf(
                PostFanType.NOTE, PostFanType.POLL, PostFanType.ARTICLE, PostFanType.LISTING, PostFanType.RECIPE,
                PostFanType.SONG, PostFanType.EPISODE,
            ),
            types,
        )
        assertEquals(listOf("Note", "Poll", "Article", "Sell", "Recipe", "Song", "Episode"), types.map { it.label })
        assertEquals(listOf(PostFanType.SONG, PostFanType.EPISODE), types.filter { it.isAudio })
    }

    @Test fun diVineIsNotInTheFan() {
        assertTrue(types.none { it.composer == ModeComposerKind.DIVINE })
        assertEquals(PostFanType.NOTE, PostFanType.of(ModeComposerKind.DIVINE))
    }

    @Test fun everyOtherModeComposerHasAType() {
        for (kind in ModeComposerKind.entries) {
            if (kind == ModeComposerKind.DIVINE) continue
            assertEquals(kind, PostFanType.of(kind).composer)
        }
        assertEquals(PostFanType.NOTE, PostFanType.of(null))
    }

    @Test fun typesAreDistinct() {
        // Note and the audio types open no composer; the rest each open their own.
        val composers = types.filter { it.composer != null }.map { it.composer }
        assertEquals(composers.size, composers.toSet().size)
        assertEquals(n, types.map { it.label }.toSet().size)
    }
}
