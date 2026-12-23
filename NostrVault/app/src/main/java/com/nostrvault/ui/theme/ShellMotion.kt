package com.nostrvault.ui.theme

import androidx.compose.animation.ContentTransform
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.SizeTransform
import androidx.compose.animation.core.FiniteAnimationSpec
import androidx.compose.animation.core.InfiniteRepeatableSpec
import androidx.compose.animation.core.snap
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.slideOutVertically
import androidx.compose.ui.graphics.TransformOrigin

/**
 * How the app's own pieces open, close and slide: page changes, the dock's
 * hold menu, the Post fan, the account bubble, the return pill, setup. iOS:
 * `ShellMotion.swift`.
 *
 * [Motion]'s specs drop the bounce under Reduce Motion but still cover the
 * same distance. These drop the distance too: nothing travels, grows or
 * bounces, things are in place at once and fade.
 *
 * [Motion.isReduced] is the default everywhere; the parameter is for tests.
 */
internal object ShellMotion {

    /** The size a piece starts from, or presses to; its own under Reduce Motion. */
    fun scale(size: Float, reduced: Boolean = Motion.isReduced): Float = if (reduced) 1f else size

    /** [spec] on something that changes place. Under Reduce Motion it is there at once. */
    fun <T> moving(spec: FiniteAnimationSpec<T>, reduced: Boolean = Motion.isReduced): FiniteAnimationSpec<T> =
        if (reduced) snap() else spec

    /** Fades in while growing from [from] out of [origin]; the fade alone under Reduce Motion. */
    fun growIn(
        spec: FiniteAnimationSpec<Float>,
        from: Float,
        origin: TransformOrigin = TransformOrigin.Center,
        reduced: Boolean = Motion.isReduced,
    ): EnterTransition {
        val fade = fadeIn(spec)
        return if (reduced) fade else fade + scaleIn(spec, initialScale = from, transformOrigin = origin)
    }

    /** The way back: fades out while going to [to]; the fade alone under Reduce Motion. */
    fun growOut(
        spec: FiniteAnimationSpec<Float>,
        to: Float,
        origin: TransformOrigin = TransformOrigin.Center,
        reduced: Boolean = Motion.isReduced,
    ): ExitTransition {
        val fade = fadeOut(spec)
        return if (reduced) fade else fade + scaleOut(spec, targetScale = to, transformOrigin = origin)
    }

    /** Rises its own height into place, as the return pill does. */
    fun riseIn(reduced: Boolean = Motion.isReduced): EnterTransition =
        if (reduced) fadeIn(Motion.fade()) else slideInVertically(Motion.bannerIn()) { it } + fadeIn(Motion.bannerIn())

    /** [riseIn] turned round, at the same speed. */
    fun sinkOut(reduced: Boolean = Motion.isReduced): ExitTransition =
        if (reduced) fadeOut(Motion.fade()) else slideOutVertically(Motion.bannerIn()) { it } + fadeOut(Motion.bannerIn())

    /** A part of a form opening in a column. Under Reduce Motion its room is there at once and it fades. */
    fun unfold(reduced: Boolean = Motion.isReduced): EnterTransition =
        if (reduced) fadeIn(Motion.fade()) else expandVertically(Motion.panel()) + fadeIn(Motion.panel())

    /**
     * The part closing. Under Reduce Motion it goes at once: a fade would hold
     * its room, and everything under it would jump up when the fade ended.
     */
    fun fold(reduced: Boolean = Motion.isReduced): ExitTransition =
        if (reduced) ExitTransition.None else shrinkVertically(Motion.panel()) + fadeOut(Motion.panel())

    /** One setup step for the next: the new one pushes the old one off to the left. */
    fun step(reduced: Boolean = Motion.isReduced): ContentTransform = if (reduced) {
        crossFade()
    } else {
        ContentTransform(
            slideInHorizontally(Motion.panel()) { it } + fadeIn(Motion.panel()),
            slideOutHorizontally(Motion.panel()) { -it } + fadeOut(Motion.panel()),
            sizeTransform = SizeTransform { _, _ -> Motion.panel() },
        )
    }

    /** One tab of a card for another, as the app's own tabs change. */
    fun tab(reduced: Boolean = Motion.isReduced): ContentTransform = if (reduced) {
        crossFade()
    } else {
        ContentTransform(
            growIn(Motion.toggle(), from = TAB_FROM, reduced = false),
            fadeOut(Motion.toggle()),
            sizeTransform = SizeTransform { _, _ -> Motion.toggle() },
        )
    }

    /** In place, and at its new size at once, so nothing under it slides. */
    private fun crossFade() = ContentTransform(fadeIn(Motion.fade()), fadeOut(Motion.fade()), sizeTransform = null)

    /** A loading placeholder's breathing: null, so it holds still, under Reduce Motion. */
    fun breathing(reduced: Boolean = Motion.isReduced): InfiniteRepeatableSpec<Float>? =
        if (reduced) null else Motion.shimmer

    /** The size a tab's page grows from. */
    const val TAB_FROM = 0.92f
}
