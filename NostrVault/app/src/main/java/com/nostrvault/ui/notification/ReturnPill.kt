package com.nostrvault.ui.notification

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.updateTransition
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Outline
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import com.nostrvault.service.ReturnPillManager
import com.nostrvault.ui.navigation.FloatingButtonRow
import com.nostrvault.ui.navigation.VoiceBarInset
import com.nostrvault.service.music.MusicPlayer
import com.nostrvault.ui.theme.Motion
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.Shade
import com.nostrvault.ui.theme.ShellMotion
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * Where the Vault tab is on screen, in root coordinates, for the return
 * pill's arrow. Null while the tab bar is folded or gone. iOS `VaultAnchor`.
 */
object VaultAnchor {
    private val _frame = MutableStateFlow<Rect?>(null)
    val frame: StateFlow<Rect?> = _frame.asStateFlow()

    internal fun set(frame: Rect?) {
        // Zero-size while the tab is still being laid out.
        _frame.value = frame?.takeIf { it.width > 0f && it.height > 0f }
    }
}

/** Marks this as the Vault tab the return pill points at. */
@Composable
fun Modifier.vaultAnchor(): Modifier {
    DisposableEffect(Unit) { onDispose { VaultAnchor.set(null) } }
    return onGloballyPositioned { VaultAnchor.set(it.boundsInRoot()) }
}

private val ArrowLength = 8.dp
private val ArrowWidth = 16.dp
/** Above the tab bar (and the mini player), and the gap a lifted floating button leaves above the pill. */
private val Gap = 8.dp
/** The tab bar's clear space above its pill: the arrow's tip sits [Gap] above the pill, not the padding. */
private val BarTopPadding = 12.dp

/**
 * What came in while the app was away, as one pill at the bottom (iOS
 * `ReturnPillLayer`): "5 mentions · 2 zaps · 1 DM", just above the tab bar
 * (and the mini player), over the Vault tab with its arrow pointing down at
 * it. The screen's floating button (Post) rises clear of it while it shows
 * and settles back as it goes. With no Vault tab on screen it sits at the
 * bottom centre with no arrow. A tap opens the Vault on its "Recent" list. Only DMs and
 * group messages: the envelope, over the Messages tab, and a tap opens the inbox or the
 * one group (Apple #3183).
 * [ReturnPillManager] decides when it shows. Fills the screen; only the pill
 * takes touches.
 */
@Composable
fun ReturnPill(modifier: Modifier = Modifier) {
    val showing by ReturnPillManager.isShowing.collectAsState()
    val text by ReturnPillManager.text.collectAsState()
    val spoken by ReturnPillManager.spoken.collectAsState()
    // Only messages: over the Messages tab with the envelope; else over the Vault (Apple #3183).
    val toMessages by ReturnPillManager.pointsAtMessages.collectAsState()
    val toGroup by ReturnPillManager.opensGroup.collectAsState()
    val vaultFrame by VaultAnchor.frame.collectAsState()
    val messagesFrame by MessagesAnchor.frame.collectAsState()
    val anchor = if (toMessages) messagesFrame else vaultFrame
    val track by MusicPlayer.current.collectAsState()
    val visible = showing && text.isNotEmpty()
    val density = LocalDensity.current

    // The arrow's tip above the screen's bottom: over the tab bar's pill, or
    // over the mini player and the voice room bar when they are up (iOS bottomInset).
    val voiceBar = VoiceBarInset.showing
    val stack = VoiceBarInset.stackAboveRow(music = track != null, voice = voiceBar)
    val tipAbove = if (stack > 0.dp) {
        FloatingButtonRow.rowBottom + stack + Gap
    } else {
        FloatingButtonRow.rowBottom - FloatingButtonRow.aboveBar + Gap
    }
    var origin by remember { mutableStateOf(Offset.Zero) }
    var pillHeight by remember { mutableIntStateOf(0) }

    // The pill and the floating button it lifts (iOS liftButtons) run on one
    // transition: they start together and take the same time, both ways.
    val coming = updateTransition(visible, label = "returnPill")
    val up = coming.animateFloat({ ShellMotion.moving(Motion.bannerIn()) }, label = "returnPillLift") { if (it) 1f else 0f }
    // How far up is up: eased only when it changes under a pill that is
    // there, as when the mini player comes. The pill's own move is [up].
    val clear = animateDpAsState(
        ReturnPillLift.clear(tipAbove, with(density) { pillHeight.toDp() }, FloatingButtonRow.rowBottom),
        animationSpec = if (coming.currentState && coming.targetState) ShellMotion.moving(Motion.bannerIn()) else snap(),
        label = "returnPillClear",
    )
    DisposableEffect(Unit) {
        FloatingButtonRow.lift = derivedStateOf { clear.value * up.value }
        onDispose { FloatingButtonRow.lift = null }
    }

    Layout(
        modifier = modifier
            .fillMaxSize()
            .onGloballyPositioned { origin = it.positionInRoot() },
        content = {
            coming.AnimatedVisibility(
                visible = { it },
                enter = ShellMotion.riseIn(),
                exit = ShellMotion.sinkOut(),
            ) {
                ReturnPillCapsule(text, spoken, arrowAt = anchor?.center?.x, toMessages = toMessages, toGroup = toGroup)
            }
        },
    ) { measurables, constraints ->
        val margin = PillStyle.sideMargin.roundToPx()
        val pill = measurables.firstOrNull()?.measure(
            Constraints(maxWidth = (constraints.maxWidth - 2 * margin).coerceAtLeast(0)),
        )
        // Kept once the pill is gone: the next one is as tall, and its button
        // must know how far to rise from the first frame.
        if (pill != null && pill.height > 0) pillHeight = pill.height
        layout(constraints.maxWidth, constraints.maxHeight) {
            pill ?: return@layout
            val w = pill.width
            val target = anchor?.center?.x?.minus(origin.x)?.toInt()
            val x = if (target == null) {
                (constraints.maxWidth - w) / 2
            } else {
                // Over the Vault tab as far as the screen's edge allows; the arrow stays on the tab.
                (target - w / 2).coerceIn(margin, (constraints.maxWidth - w - margin).coerceAtLeast(margin))
            }
            val y = constraints.maxHeight - tipAbove.roundToPx() - pill.height
            pill.place(x, y)
        }
    }
}

/** How far up the floating buttons stand clear of the pill. */
internal object ReturnPillLift {
    /** [tip]: the pill's arrow above the screen's bottom; [row]: the button row's bottom edge above it. */
    fun clear(tip: Dp, pill: Dp, row: Dp): Dp =
        if (pill <= 0.dp) 0.dp else (tip + pill + Gap - row).coerceAtLeast(0.dp)
}

/**
 * The accent capsule and, when [arrowAt] is known, its arrow: one shape, so
 * the shadow and the tap cover both. [arrowAt] is the Vault tab's centre in
 * root coordinates; the shape gets it relative to the pill's left edge.
 */
@Composable
private fun ReturnPillCapsule(text: String, spoken: String, arrowAt: Float?, toMessages: Boolean, toGroup: Boolean = false) {
    var left by remember { mutableStateOf(0f) }
    val shape = remember(arrowAt, left) { ReturnPillShape(arrowAt?.minus(left)) }
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        modifier = Modifier
            .onGloballyPositioned { left = it.positionInRoot().x }
            .shadow(8.dp, shape, ambientColor = ShadowColor, spotColor = ShadowColor)
            .background(PillTone.ACCENT.color(), shape)
            .clip(shape)
            .clickable(onClick = ReturnPillManager::open)
            .padding(bottom = if (arrowAt != null) ArrowLength else 0.dp)
            .padding(vertical = PillSize.REGULAR.vertical, horizontal = PillSize.REGULAR.horizontal)
            .semantics(mergeDescendants = true) {
                role = Role.Button
                contentDescription = "While you were away: $spoken. Opens " + when {
                    toGroup -> "the group."
                    toMessages -> "Messages."
                    else -> "the Vault."
                }
            },
    ) {
        PillIcon(if (toMessages) NostrVaultIcons.Messages else NostrVaultIcons.TabVault)
        PillText(text)
    }
}

private val ShadowColor = Shade.copy(alpha = 0.4f)

/**
 * A capsule with a small triangle hanging from its bottom edge at [arrowAt]
 * (px from the pill's left), kept on the straight part of the capsule. The
 * arrow is inside the bounds: the capsule is the top part, the arrow the
 * bottom [ArrowLength]. No arrow when [arrowAt] is null.
 */
private class ReturnPillShape(private val arrowAt: Float?) : Shape {
    override fun createOutline(size: Size, layoutDirection: LayoutDirection, density: Density): Outline {
        if (arrowAt == null) {
            return Outline.Rounded(RoundRect(0f, 0f, size.width, size.height, CornerRadius(size.height / 2)))
        }
        val arrow = with(density) { ArrowLength.toPx() }
        val half = with(density) { ArrowWidth.toPx() } / 2
        val h = size.height - arrow
        val radius = h / 2
        val along = arrowAt.coerceIn(radius, (size.width - radius).coerceAtLeast(radius))
        val path = Path().apply {
            addRoundRect(RoundRect(0f, 0f, size.width, h, CornerRadius(radius)))
            moveTo(along - half, h - 1f)
            lineTo(along + half, h - 1f)
            lineTo(along, size.height)
            close()
        }
        return Outline.Generic(path)
    }
}
