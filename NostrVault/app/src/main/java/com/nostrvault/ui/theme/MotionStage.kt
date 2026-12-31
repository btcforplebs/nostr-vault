package com.nostrvault.ui.theme

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.lazy.LazyItemScope
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Modifier
import androidx.navigation.NavGraphBuilder
import androidx.navigation.NavHostController
import androidx.navigation.compose.NavHost
import kotlin.math.max
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch

/**
 * One running move per object. Asking for a new one stops the old one where
 * it is on screen, so two never pull at the same thing; the new one is
 * written to start from there. Speeds stay in [Motion]; this only says who is
 * driving. iOS: FeedTapOpen, and MotionStage once the engine lands there.
 *
 * Main thread only, like everything it moves.
 */
class MotionStage {
    private val moves = HashMap<Any, Job>()

    fun isMoving(target: Any): Boolean = moves[target]?.isActive == true

    /**
     * Runs [move] as [target]'s one move. [onSettled] runs when it ends by
     * itself or its scope goes, but not when another move took its place:
     * what is on screen is that one's by then.
     */
    fun run(
        target: Any,
        scope: CoroutineScope,
        onSettled: () -> Unit = {},
        move: suspend CoroutineScope.() -> Unit,
    ): Job {
        // Off the books first, so its ending is not taken for the object settling.
        moves.remove(target)?.cancel()
        // Lazy, so it is on the books before its first line runs. The
        // completion handler runs even if the scope is already gone.
        val job = scope.launch(start = CoroutineStart.LAZY, block = move)
        moves[target] = job
        job.invokeOnCompletion {
            if (moves[target] === job) {
                moves.remove(target)
                onSettled()
            }
        }
        job.start()
        return job
    }
}

/**
 * Keeps showing the last value while something moves, then the newest: a
 * regroup landing in the middle of a tap would pull the rows from under it
 * (iOS FeedTapOpen.remaining).
 */
class MotionHold<T : Any> {
    private var shown: T? = null

    /** [isMoving] is read only when there is a change to hold back. */
    fun show(latest: T, isMoving: () -> Boolean): T {
        val now = shown
        if (now != null && now !== latest && isMoving()) return now
        shown = latest
        return latest
    }
}

/**
 * The frame clock for a surface that draws itself, like the relay river: it
 * calls [tick] with the time in seconds while [awake] (snapshot state), then
 * sleeps until that turns true again. [restMs] is the least time between two
 * frames, 0 for every frame the screen has. Runs until cancelled, so run it
 * only while the surface is on screen.
 */
suspend fun runFrameClock(awake: () -> Boolean, onWake: () -> Unit, restMs: () -> Long, tick: (Double) -> Unit) {
    while (true) {
        snapshotFlow(awake).first { it }
        onWake()
        while (awake()) {
            val started = withFrameNanos { tick(it / 1e9); it }
            val rest = restMs()
            if (rest > 0) delay(max(0L, rest - (System.nanoTime() - started) / 1_000_000))
        }
    }
}

/**
 * Shows [value] in a card that comes up from below, and keeps the last one on
 * screen while it leaves. Under Reduce Motion it only fades.
 */
@Composable
fun <T : Any> MotionCard(value: T?, modifier: Modifier = Modifier, content: @Composable (T) -> Unit) {
    var last by remember { mutableStateOf(value) }
    if (value != null) last = value
    val (enter, exit) = cardTransition(Motion.isReduced)
    AnimatedVisibility(visible = value != null, enter = enter, exit = exit, modifier = modifier) { last?.let { content(it) } }
}

internal fun cardTransition(reduced: Boolean): Pair<EnterTransition, ExitTransition> {
    val fade = fadeIn(Motion.control()) to fadeOut(Motion.control())
    if (reduced) return fade
    return fade.first + slideInVertically(Motion.control()) { it / 2 } to fade.second + slideOutVertically(Motion.control()) { it / 2 }
}

/**
 * Pages inside a panel, one opening over the other with the app's own push:
 * into depth and back out. Under Reduce Motion they only fade.
 */
@Composable
fun PushNavHost(navController: NavHostController, startDestination: String, modifier: Modifier = Modifier, pages: NavGraphBuilder.() -> Unit) = NavHost(
    navController, startDestination, modifier,
    enterTransition = { ShellMotion.growIn(Motion.fade(), from = 0.80f) },
    exitTransition = { ShellMotion.growOut(Motion.fade(), to = 1.10f) },
    popEnterTransition = { ShellMotion.growIn(Motion.fade(), from = 1.10f) },
    popExitTransition = { ShellMotion.growOut(Motion.fade(), to = 0.80f) },
    builder = pages,
)

/** Fades from one page to another in the same place: a relay's chats over Messages. */
@Composable
fun <T> MotionSwap(page: T, modifier: Modifier = Modifier, content: @Composable (T) -> Unit) = AnimatedContent(
    targetState = page,
    transitionSpec = { fadeIn(Motion.control()) togetherWith fadeOut(Motion.control()) },
    modifier = modifier,
    label = "swap",
) { content(it) }

/** A row of a lazy list that glides to its new place when the order changes. Under Reduce Motion it is just there. */
fun LazyItemScope.motionItem(): Modifier = if (Motion.isReduced) Modifier else Modifier.animateItem()

/**
 * 0 to 1 once, when the surface first shows, and 1 from then on, also after
 * leaving and coming back. Under Reduce Motion it is 1 at once. Read it while
 * drawing, so a frame doesn't recompose.
 */
@Composable
fun rememberFillOnce(): State<Float> {
    var played by rememberSaveable { mutableStateOf(Motion.isReduced) }
    val fill = remember { Animatable(if (played) 1f else 0f) }
    LaunchedEffect(Unit) {
        fill.animateTo(1f, Motion.fillOnce())
        played = true
    }
    return fill.asState()
}
