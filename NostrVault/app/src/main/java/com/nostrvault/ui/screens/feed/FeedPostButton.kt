package com.nostrvault.ui.screens.feed

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.animation.core.EaseInOut
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.FeedMode
import com.nostrvault.ui.components.blockedWhen
import com.nostrvault.ui.components.chromeFab
import com.nostrvault.ui.components.rememberChromeFolded
import com.nostrvault.ui.navigation.FloatingButtonRow.floatingRowButton
import com.nostrvault.ui.theme.*

/**
 * The feed's floating Post button (iOS FeedView's compose capsule). A tap
 * writes what the feed shows: [modeComposer]. Hold it, or swipe up from it,
 * and a quarter circle of post types fans out; let go on one to open that
 * composer (Logen 2026-12-04). iOS twin: Tal's post fan.
 */
@Composable
internal fun FeedPostButton(
    feedMode: FeedMode,
    modeComposer: com.nostrvault.ui.screens.ModeComposerKind?,
    meterLift: Dp,
    onPost: () -> Unit,
    /** False: a plain button, no fan (the Relays feed posts only a note). */
    fanEnabled: Boolean = true,
    /** Hold or swipe up and let go on a type in the fan (PostFan.kt). */
    onPickType: (PostFanType) -> Unit = { onPost() },
) {
    // Reading the flag inside this slot keeps recomposition scoped to the
    // FAB — the feed list never re-renders when it shows/hides.
    // The FAB folds with the bars, following the finger.
    val folded by rememberChromeFolded()
    // Reels has its own reply button, and the rail sits where the FAB would.
    if (feedMode != FeedMode.REELS) Box(Modifier.chromeFab().blockedWhen(folded).padding(bottom = meterLift)) {
        // iOS-style gradient "Post" capsule (FeedView compose FAB)
        val colors = LocalNostrVaultColors.current
        val fan = remember { PostFanState() }
        val types = remember(fanEnabled) { if (fanEnabled) PostFanType.entries.toList() else emptyList() }
        val current = PostFanType.of(modeComposer)
        val view = LocalView.current
        val latestPost by rememberUpdatedState(onPost)
        val latestPick by rememberUpdatedState(onPickType)
        val scale by animateFloatAsState(if (fan.isPressed) 0.94f else 1f, label = "postFanPress")
        // The glyph turns from + to x while the fan is open, and back
        // (Logen 2026-12-08); Reduce Motion crossfades without the turn.
        val turn by animateFloatAsState(
            if (fan.isOpen) 1f else 0f,
            animationSpec = if (Motion.isReduced) tween(PostFan.DIM_FADE_MS, easing = EaseInOut)
            else tween(240, easing = EaseInOut),
            label = "postFanGlyph",
        )
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .floatingRowButton()
                .then(
                    if (fanEnabled) Modifier.postFanGesture(fan, types, view, onTap = { latestPost() }, onPick = { latestPick(it) })
                    else Modifier.clickable { latestPost() },
                )
                .semantics(mergeDescendants = true) {
                    role = Role.Button
                    onClick(label = "Post") { latestPost(); true }
                    customActions = types.map { t -> CustomAccessibilityAction("Post a ${t.label}") { latestPick(t); true } }
                },
        ) {
            // Under the button, so its shade never dims the button itself.
            if (fanEnabled) PostFanArc(fan, types, current)
            Surface(
                shape = RoundedCornerShape(50),
                color = Color.Transparent,
                modifier = Modifier
                    .graphicsLayer { scaleX = scale; scaleY = scale }
                    .shadow(
                        elevation = 8.dp,
                        shape = RoundedCornerShape(50),
                        ambientColor = colors.primary.copy(alpha = 0.35f),
                        spotColor = colors.primary.copy(alpha = 0.35f),
                    ),
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    modifier = Modifier
                        .background(
                            Brush.linearGradient(
                                listOf(colors.primary, colors.primaryLight),
                            ),
                            RoundedCornerShape(50),
                        )
                        .height(48.dp)
                        .padding(horizontal = 18.dp),
                ) {
                    Box(Modifier.size(18.dp), contentAlignment = Alignment.Center) {
                    Icon(
                        when (modeComposer) {
                            com.nostrvault.ui.screens.ModeComposerKind.ARTICLE -> NostrVaultIcons.Articles
                            com.nostrvault.ui.screens.ModeComposerKind.RECIPE -> NostrVaultIcons.Recipes
                            com.nostrvault.ui.screens.ModeComposerKind.LISTING -> NostrVaultIcons.Marketplace
                            else -> NostrVaultIcons.Compose
                        },
                        contentDescription = null,
                        tint = OnAccent,
                        modifier = Modifier.size(18.dp).graphicsLayer { alpha = 1f - turn },
                    )
                    Icon(
                        NostrVaultIcons.Create,
                        contentDescription = null,
                        tint = OnAccent,
                        modifier = Modifier.size(20.dp).graphicsLayer {
                            alpha = turn
                            rotationZ = if (Motion.isReduced) 45f else 45f * turn
                        },
                    )
                    }
                    Text(
                        text = modeComposer?.buttonTitle ?: "Post",
                        color = OnAccent,
                        fontSize = 14.sp,
                        fontWeight = FontWeight.Bold,
                    )
                }
            }
        }
    }
}
