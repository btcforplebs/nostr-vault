package com.nostrvault.ui.theme

import androidx.compose.animation.ExitTransition
import androidx.compose.animation.core.SnapSpec
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.ui.graphics.TransformOrigin
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/** Reduce Motion: nothing travels, grows or bounces, it only fades. */
class ShellMotionTest {
    private val corner = TransformOrigin(1f, 1f)

    @Test fun aPageGrowsOutOfItsPlaceAndBack() {
        assertEquals(
            fadeIn(Motion.fade()) + scaleIn(Motion.fade(), 0.8f, corner),
            ShellMotion.growIn(Motion.fade(), from = 0.8f, origin = corner, reduced = false),
        )
        assertEquals(
            fadeOut(Motion.fade()) + scaleOut(Motion.fade(), 1.1f, corner),
            ShellMotion.growOut(Motion.fade(), to = 1.1f, origin = corner, reduced = false),
        )
    }

    @Test fun underReduceMotionItOnlyFades() {
        assertEquals(fadeIn(Motion.fade()), ShellMotion.growIn(Motion.fade(), from = 0.8f, reduced = true))
        assertEquals(fadeOut(Motion.fade()), ShellMotion.growOut(Motion.fade(), to = 1.1f, reduced = true))
        assertEquals(fadeIn(Motion.fade()), ShellMotion.riseIn(reduced = true))
        assertEquals(fadeOut(Motion.fade()), ShellMotion.sinkOut(reduced = true))
        assertEquals(fadeIn(Motion.fade()), ShellMotion.unfold(reduced = true))
    }

    @Test fun withMotionOnThePillRisesAndAFormPartUnfolds() {
        assertNotEquals(fadeIn(Motion.bannerIn()), ShellMotion.riseIn(reduced = false))
        assertNotEquals(fadeOut(Motion.bannerIn()), ShellMotion.sinkOut(reduced = false))
        assertNotEquals(fadeIn(Motion.panel()), ShellMotion.unfold(reduced = false))
        assertNotEquals(ExitTransition.None, ShellMotion.fold(reduced = false))
    }

    /** A fading part would hold its room, and what is under it would jump up at the end. */
    @Test fun underReduceMotionAClosingFormPartGoesAtOnce() {
        assertEquals(ExitTransition.None, ShellMotion.fold(reduced = true))
    }

    @Test fun setupStepsAndTabsFadeInPlaceAtTheirNewSize() {
        for (change in listOf(ShellMotion.step(reduced = true), ShellMotion.tab(reduced = true))) {
            assertEquals(fadeIn(Motion.fade()), change.targetContentEnter)
            assertEquals(fadeOut(Motion.fade()), change.initialContentExit)
            assertNull(change.sizeTransform)
        }
        for (change in listOf(ShellMotion.step(reduced = false), ShellMotion.tab(reduced = false))) {
            assertNotEquals(fadeIn(Motion.fade()), change.targetContentEnter)
            assertNotNull(change.sizeTransform)
        }
    }

    @Test fun aPressedOrLitPieceKeepsItsSizeUnderReduceMotion() {
        assertEquals(0.94f, ShellMotion.scale(0.94f, reduced = false), 0f)
        assertEquals(1f, ShellMotion.scale(0.94f, reduced = true), 0f)
        assertEquals(1f, ShellMotion.scale(1.12f, reduced = true), 0f)
    }

    @Test fun aMoveIsThereAtOnceUnderReduceMotion() {
        val spec = Motion.bannerIn<Float>()
        assertSame(spec, ShellMotion.moving(spec, reduced = false))
        assertTrue(ShellMotion.moving(spec, reduced = true) is SnapSpec)
    }

    @Test fun aPlaceholderHoldsStillUnderReduceMotion() {
        assertNotNull(ShellMotion.breathing(reduced = false))
        assertNull(ShellMotion.breathing(reduced = true))
    }
}
