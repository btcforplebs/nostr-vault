package com.nostrvault.ui.screens.feed

import android.view.View
import androidx.compose.animation.core.EaseIn
import androidx.compose.animation.core.EaseInOut
import androidx.compose.animation.core.EaseOutCubic
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shadow
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.layout
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.ui.navigation.DockHold
import com.nostrvault.ui.screens.ModeComposerKind
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.Motion
import com.nostrvault.ui.theme.NostrVaultIcons
import kotlin.math.PI
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.roundToInt
import kotlin.math.sin

/**
 * The post types the fan lists, in fan order: the first sits straight above
 * the button (where a swipe up lands, nearest the thumb), the last straight
 * to its left. [composer] null is the plain note composer. Only types
 * Android can compose today (Logen 2026-12-04, Tod thread f2e3d285).
 * diVine is left out of the fan and Sell sits before Recipe, matching
 * Apple (Logen 2026-12-04, Tod thread 41cbdb51); the diVine composer still
 * opens from its own mode. Song and Episode (Logen 2026-12-06, Apple #3172)
 * sit last and open audio publishing, not a composer ([isAudio]).
 */
enum class PostFanType(val label: String, val composer: ModeComposerKind?) {
    NOTE("Note", null),
    POLL("Poll", ModeComposerKind.POLL),
    ARTICLE("Article", ModeComposerKind.ARTICLE),
    LISTING("Sell", ModeComposerKind.LISTING),
    RECIPE("Recipe", ModeComposerKind.RECIPE),
    SONG("Song", null),
    EPISODE("Episode", null);

    /** Publishes audio (PostFanAudio.kt) rather than opening a composer. */
    val isAudio: Boolean get() = this == SONG || this == EPISODE

    val icon: ImageVector
        get() = when (this) {
            NOTE -> NostrVaultIcons.Compose
            POLL -> NostrVaultIcons.Polls
            ARTICLE -> NostrVaultIcons.Articles
            RECIPE -> NostrVaultIcons.Recipes
            LISTING -> NostrVaultIcons.Marketplace
            SONG -> NostrVaultIcons.Music
            EPISODE -> NostrVaultIcons.Mic
        }

    companion object {
        /** The type a plain tap writes: [composer]'s, or a note (also for diVine, which has no fan row). */
        fun of(composer: ModeComposerKind?): PostFanType = entries.firstOrNull { it.composer == composer } ?: NOTE
    }
}

/**
 * The quarter-circle geometry, centred on the post button. Angles are
 * degrees, counter-clockwise from the right: 90 is straight up, 180 is
 * straight left (the button sits at the right edge, so the fan opens up and
 * to the left).
 */
object PostFan {
    /** Ring radius, item circle and the label's distance in from the ring. */
    /** 208 keeps seven circles (15 degrees apart) clear of each other, as on Apple. */
    val RADIUS: Dp = 208.dp
    val ITEM: Dp = 46.dp
    val LABEL_IN: Dp = 40.dp
    /**
     * Past this far from where the finger went down, the slide's direction
     * picks (Logen 2026-12-08, Apple PostFanLayout.deadZone): the finger
     * need not reach a circle, so a quick flick picks. Inside it nothing.
     */
    val DEAD_ZONE: Dp = 28.dp
    /** Degrees a slide may lean right of straight up and still pick the first item. */
    const val UP_OVERSHOOT_DEG = 30.0
    /** Degrees below level-left a slide may dip and still pick the last item; lower is sliding back down. */
    const val BELOW_LEVEL_DEG = 12.0

    // Motion, matching Apple's PostFanLayout.
    /** The shade's fade in and out, ms, ease in-out. */
    const val DIM_FADE_MS = 220
    /** Gap between one item blooming out and the next, ms. */
    const val OPEN_STAGGER_MS = 30
    /** Gap between one item folding back and the next, ms. */
    const val CLOSE_STAGGER_MS = 20
    /** How small an item starts (and folds back to), of its full size. */
    const val BLOOM_FROM = 0.3f
    /** How far the lit item lifts. */
    val HOVER_LIFT: Dp = 6.dp

    /** When item [index] starts blooming out, ms after open: the first first. */
    fun openDelayMs(index: Int): Int = index * OPEN_STAGGER_MS

    /** When item [index] of [count] starts folding back, ms after close: the reverse. */
    fun closeDelayMs(index: Int, count: Int): Int = maxOf(0, count - 1 - index) * CLOSE_STAGGER_MS

    const val FIRST_DEG = 90.0
    const val LAST_DEG = 180.0

    /** Where item [index] of [count] sits on the arc. */
    fun angleDeg(index: Int, count: Int): Double =
        if (count <= 1) FIRST_DEG else FIRST_DEG + (LAST_DEG - FIRST_DEG) * index / (count - 1)

    /** The angle of an offset from the centre ([dy] down is positive, as on screen), 0..360. */
    fun angleOf(dx: Float, dy: Float): Double {
        val a = atan2(-dy.toDouble(), dx.toDouble()) * 180.0 / PI
        return if (a < 0) a + 360.0 else a
    }

    /**
     * The item a slide of ([dx], [dy]) px from where the finger went down
     * points at, or null: inside the dead zone ([deadPx]), or pointing away
     * from the fan or back down. Each item owns the slice of angle around it.
     */
    fun pick(dx: Float, dy: Float, count: Int, deadPx: Float): Int? {
        if (count <= 0) return null
        if (hypot(dx, dy) < deadPx) return null
        val a = angleOf(dx, dy)
        // Straight up and a little right reads as just under 90, not 360-ish.
        val up = if (a > 270.0) a - 360.0 else a
        if (up < FIRST_DEG - UP_OVERSHOOT_DEG || up > LAST_DEG + BELOW_LEVEL_DEG) return null
        if (count == 1) return 0
        val step = (LAST_DEG - FIRST_DEG) / (count - 1)
        return ((up - FIRST_DEG) / step).roundToInt().coerceIn(0, count - 1)
    }

    /** Item [index]'s centre as an offset from the button's centre, in the units of [radius]. */
    fun position(index: Int, count: Int, radius: Float): Offset {
        val rad = angleDeg(index, count) * PI / 180.0
        return Offset((radius * cos(rad)).toFloat(), (-radius * sin(rad)).toFloat())
    }
}

/** The fan's state while the finger is down on the post button. */
@Stable
class PostFanState {
    var isOpen by mutableStateOf(false)
        private set
    var isPressed by mutableStateOf(false)
        internal set
    var hovered by mutableStateOf<PostFanType?>(null)
        private set

    internal fun open() {
        hovered = null
        isOpen = true
    }

    /** Returns true when the finger moved onto a new type (a tick). */
    internal fun hover(type: PostFanType?): Boolean {
        if (type == hovered) return false
        hovered = type
        return type != null
    }

    internal fun close() {
        isOpen = false
        hovered = null
    }
}

/**
 * The post button's gesture, on the dock hold engine's numbers
 * ([DockHold]): a tap is [onTap]; holding [DockHold.HOLD_MS] or sliding
 * [DockHold.OPEN_SLIDE] (a swipe up) opens the fan, the highlight follows the
 * slide's direction from where the finger went down, past a short dead zone
 * ([PostFan.DEAD_ZONE]), and letting go with a type lit picks it, so a quick
 * flick picks. Letting go in the dead zone or after sliding back down
 * cancels, except a slow tap (DockHold.graceTap) which is still a tap. A
 * cancelled gesture (the pointer taken away) shuts the fan too.
 */
internal fun Modifier.postFanGesture(
    state: PostFanState,
    types: List<PostFanType>,
    view: View,
    onTap: () -> Unit,
    onPick: (PostFanType) -> Unit,
): Modifier = pointerInput(state, types) {
    val openPx = DockHold.OPEN_SLIDE.toPx()
    val deadPx = PostFan.DEAD_ZONE.toPx()
    awaitEachGesture {
        val down = awaitFirstDown(requireUnconsumed = false)
        fun typeAt(p: Offset): PostFanType? =
            PostFan.pick(p.x - down.position.x, p.y - down.position.y, types.size, deadPx)?.let { types[it] }

        state.isPressed = true
        var early: DockHold.Early? = null
        var at = down.position
        withTimeoutOrNull(DockHold.HOLD_MS) {
            while (early == null) {
                val ev = awaitPointerEvent()
                val change = ev.changes.firstOrNull { it.id == down.id }
                val released = change == null || !change.pressed
                change?.let { at = it.position }
                early = DockHold.early(released, (at - down.position).getDistance(), openPx)
            }
        }
        state.isPressed = false
        if (early == DockHold.Early.TAP) {
            onTap()
            return@awaitEachGesture
        }

        DockHold.perform(view, DockHold.Haptic.OPEN)
        state.open()
        var slid = early == DockHold.Early.OPEN
        var visited = state.hover(typeAt(at)) || state.hovered != null
        var upAt = down.uptimeMillis
        var lifted = false
        try {
            while (true) {
                val ev = awaitPointerEvent()
                val change = ev.changes.firstOrNull { it.id == down.id } ?: break
                change.consume()
                at = change.position
                upAt = change.uptimeMillis
                if ((at - down.position).getDistance() >= openPx) slid = true
                if (!change.pressed) { lifted = true; break }
                if (state.hover(typeAt(at))) DockHold.perform(view, DockHold.Haptic.ROW)
                if (state.hovered != null) visited = true
            }
        } finally {
            // Cancelled (the node left, the gesture was taken): never stay open.
            if (!lifted) state.close()
        }
        if (!lifted) return@awaitEachGesture
        val picked = typeAt(at)
        state.close()
        val onButton = at.x in 0f..size.width.toFloat() && at.y in 0f..size.height.toFloat()
        if (picked != null) {
            DockHold.perform(view, DockHold.Haptic.PICK)
            onPick(picked)
        } else if (DockHold.graceTap(upAt - down.uptimeMillis, slid, visited, onButton)) {
            onTap()
        }
    }
}

/**
 * The fan itself, drawn around its parent's centre (the post button) and
 * taking no room or touches: the button's gesture does the hit testing.
 * [current] is what a plain tap writes, ringed in the accent.
 */
@Composable
internal fun PostFanArc(state: PostFanState, types: List<PostFanType>, current: PostFanType) {
    val colors = LocalNostrVaultColors.current
    val side = (PostFan.RADIUS + PostFan.ITEM) * 2
    Box(
        Modifier.layout { measurable, _ ->
            val px = side.roundToPx()
            val p = measurable.measure(Constraints.fixed(px, px))
            layout(0, 0) { p.place(-px / 2, -px / 2) }
        },
    ) {
        // Always composed and driven by isOpen (Logen 2026-12-08): the shade
        // fades in as the items bloom out of the button one after another,
        // and out as they fold back in reverse. Nothing enters or leaves, so
        // a fast flick only ever settles fully open or fully shut.
        val open = state.isOpen
        val reduced = Motion.isReduced
        val shade by animateFloatAsState(
            if (open) 1f else 0f,
            animationSpec = tween(PostFan.DIM_FADE_MS, easing = EaseInOut),
            label = "postFanShade",
        )
        Box(Modifier.fillMaxSize()) {
            // A soft dark quarter behind the ring keeps it readable over any feed.
            Canvas(Modifier.fillMaxSize()) {
                if (shade <= 0f) return@Canvas
                val r = (PostFan.RADIUS + PostFan.ITEM).toPx()
                drawCircle(
                    brush = Brush.radialGradient(
                        0f to Color.Black.copy(alpha = 0.55f),
                        0.75f to Color.Black.copy(alpha = 0.4f),
                        1f to Color.Transparent,
                        center = center,
                        radius = r,
                    ),
                    radius = r,
                    center = center,
                    alpha = shade,
                )
            }
            types.forEachIndexed { i, type ->
                val bloom by animateFloatAsState(
                    if (open) 1f else 0f,
                    animationSpec = when {
                        reduced -> tween(PostFan.DIM_FADE_MS, easing = EaseInOut)
                        open -> tween(260, delayMillis = PostFan.openDelayMs(i), easing = EaseOutCubic)
                        else -> tween(160, delayMillis = PostFan.closeDelayMs(i, types.size), easing = EaseIn)
                    },
                    label = "postFanBloom",
                )
                PostFanItem(
                    type = type,
                    centre = PostFan.position(i, types.size, PostFan.RADIUS.value),
                    labelCentre = PostFan.position(i, types.size, (PostFan.RADIUS - PostFan.LABEL_IN).value),
                    bloom = { bloom },
                    reduced = reduced,
                    hovered = open && state.hovered == type,
                    current = type == current,
                    accent = colors.primary,
                    accentLight = colors.primaryLight,
                )
            }
        }
    }
}

@Composable
private fun BoxScope.PostFanItem(
    type: PostFanType,
    centre: Offset,
    labelCentre: Offset,
    /** 0 folded into the button .. 1 out on the ring; read in the layer, not here. */
    bloom: () -> Float,
    reduced: Boolean,
    hovered: Boolean,
    current: Boolean,
    accent: Color,
    accentLight: Color,
) {
    val scale by animateFloatAsState(
        if (hovered) 1.12f else 1f,
        animationSpec = DockHold.swiftSpring(0.18f, 0.75f),
        label = "postFanItemScale",
    )
    val lift by animateDpAsState(
        if (hovered) PostFan.HOVER_LIFT else 0.dp,
        animationSpec = DockHold.swiftSpring(0.18f, 0.75f),
        label = "postFanItemLift",
    )
    // Folded, an item sits small and clear, pulled in toward the button.
    fun reach(b: Float) = if (reduced) 1f else PostFan.BLOOM_FROM + (1f - PostFan.BLOOM_FROM) * b
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .align(Alignment.Center)
            .offset {
                val r = reach(bloom())
                IntOffset((centre.x * r).dp.roundToPx(), (centre.y * r).dp.roundToPx() - lift.roundToPx())
            }
            .graphicsLayer {
                val b = bloom()
                val s = reach(b) * scale
                scaleX = s; scaleY = s
                alpha = b.coerceIn(0f, 1f)
            }
            .size(PostFan.ITEM)
            .shadow(8.dp, CircleShape, ambientColor = Color.Black.copy(alpha = 0.4f), spotColor = Color.Black.copy(alpha = 0.4f))
            .background(
                if (hovered) Brush.linearGradient(listOf(accent, accentLight))
                else Brush.linearGradient(listOf(Color(0xFF2A2A2E), Color(0xFF1C1C1F))),
                CircleShape,
            )
            .then(if (current && !hovered) Modifier.border(2.dp, accent, CircleShape) else Modifier),
    ) {
        Icon(type.icon, contentDescription = null, tint = if (hovered) Color.White else if (current) accent else Color.White, modifier = Modifier.size(21.dp))
    }
    Text(
        text = type.label,
        style = TextStyle(
            color = Color.White,
            fontSize = 12.sp,
            fontWeight = if (hovered || current) FontWeight.Bold else FontWeight.Medium,
            shadow = Shadow(Color.Black.copy(alpha = 0.8f), Offset(0f, 1f), 4f),
        ),
        maxLines = 1,
        modifier = Modifier
            .align(Alignment.Center)
            .offset {
                val r = reach(bloom())
                IntOffset((labelCentre.x * r).dp.roundToPx(), (labelCentre.y * r).dp.roundToPx() - lift.roundToPx())
            }
            .graphicsLayer { alpha = bloom().coerceIn(0f, 1f) },
    )
}
