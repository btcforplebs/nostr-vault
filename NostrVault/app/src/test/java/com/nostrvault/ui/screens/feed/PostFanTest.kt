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
    private val dead = 28f

    /** A slide of [r] px from where the finger went down, at [deg] (90 = up, 180 = left). */
    private fun at(deg: Double, r: Float): Pair<Float, Float> {
        val rad = deg * PI / 180
        return (r * cos(rad)).toFloat() to (-r * sin(rad)).toFloat()
    }

    private fun pickAt(deg: Double, r: Float = 208f): PostFanType? {
        val (dx, dy) = at(deg, r)
        return PostFan.pick(dx, dy, n, dead)?.let { types[it] }
    }

    @Test fun noteIsFirstAndSitsStraightUp() {
        assertEquals(PostFanType.NOTE, types.first())
        assertEquals(90.0, PostFan.angleDeg(0, n), 0.0)
        assertEquals(PostFanType.NOTE, pickAt(90.0))
    }

    @Test fun aSwipeStraightUpLandsOnNote() {
        assertEquals(PostFanType.NOTE, PostFan.pick(0f, -120f, n, dead)?.let { types[it] })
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

    @Test fun insideTheDeadZonePicksNothing() {
        assertNull(PostFan.pick(0f, 0f, n, dead))
        assertNull(pickAt(90.0, dead - 1f))
        assertEquals(PostFanType.NOTE, pickAt(90.0, dead))
    }

    @Test fun aShortFlickOrOneFarPastTheRingStillPicks() {
        // Picking from a distance (Logen 2026-12-08): direction, not reach.
        for (i in 0 until n) {
            assertEquals(types[i], pickAt(PostFan.angleDeg(i, n), 40f))
            assertEquals(types[i], pickAt(PostFan.angleDeg(i, n), 900f))
        }
    }

    @Test fun bloomStaggersOutFirstFirstAndFoldsBackInReverse() {
        assertEquals(0, PostFan.openDelayMs(0))
        assertTrue(PostFan.openDelayMs(1) > PostFan.openDelayMs(0))
        assertEquals(0, PostFan.closeDelayMs(n - 1, n))
        assertTrue(PostFan.closeDelayMs(0, n) > PostFan.closeDelayMs(1, n))
        assertTrue(PostFan.openDelayMs(n - 1) <= 250 && PostFan.closeDelayMs(0, n) <= 250)
        assertTrue(PostFan.DIM_FADE_MS in 200..250)
    }

    @Test fun downOrRightPicksNothing() {
        assertNull(pickAt(0.0))
        assertNull(pickAt(270.0))
        assertNull(pickAt(45.0))
        assertNull(pickAt(225.0))
    }

    @Test fun aLittlePastEitherEndStillPicksTheEnd() {
        assertEquals(PostFanType.NOTE, pickAt(75.0))
        assertEquals(PostFanType.NOTE, pickAt(65.0))
        assertEquals(types.last(), pickAt(190.0))
        // Further down is sliding back down: nothing.
        assertNull(pickAt(200.0))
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
