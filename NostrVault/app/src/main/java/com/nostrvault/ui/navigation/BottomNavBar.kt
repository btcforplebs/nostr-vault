package com.nostrvault.ui.navigation

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Outline
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import com.nostrvault.ui.components.NewsDot
import com.nostrvault.ui.components.blockedWhen
import com.nostrvault.ui.theme.ShellMotion
import kotlin.math.roundToInt
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.stateDescription
import com.nostrvault.data.model.VaultMode
import com.nostrvault.ui.components.AvatarImage
import com.nostrvault.ui.components.glassPillBackground
import com.nostrvault.ui.components.zapFlightOrigin
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.Ink
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.LocalOledMode
import com.nostrvault.ui.theme.Motion
import com.nostrvault.ui.notification.messagesAnchor
import com.nostrvault.ui.notification.vaultAnchor
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.SecondaryGroupedBg
import com.nostrvault.ui.theme.ZapOrange

/**
 * Floating pill-shaped bottom navigation bar matching the iOS tab structure.
 * Tab order: Feed | Search | Profile (center, avatar) | WoT | Vault
 *
 * Profile tab shows user avatar with a colored ring and supports
 * long-press to trigger account switching.
 */

/**
 * How much of the screen's bottom edge the floating nav bar covers, including
 * the system navigation inset under it; zero while the bar is hidden.
 *
 * The bar is laid over the tab content rather than beside it, so its height
 * never reaches a screen's insets or Scaffold padding. Lists get away with a
 * fixed bottom content padding; a full-bleed screen whose controls sit at the
 * bottom edge (Reels) needs the real number. Measured by [NostrVaultNavHost].
 * Mirrors iOS `floatingTabBarHeight`.
 */
object FloatingNavBarInset {
    val height: MutableState<Dp> = mutableStateOf(0.dp)
}

data class BottomNavItem(
    val screen: Screen,
    val label: String,
    val icon: ImageVector,
)

val bottomNavItems = listOf(
    BottomNavItem(Screen.Feed, "Feed", NostrVaultIcons.TabFeed),
    // Messages in Search's old slot (Logen 2026-12-02): the DM inbox and Requests.
    // Searching everyone is the WoT page's search; your own stuff, the Vault's.
    BottomNavItem(Screen.DMInbox, "Messages", NostrVaultIcons.Messages),
    BottomNavItem(Screen.Profile, "Profile", NostrVaultIcons.Profile), // center
    // WOT before Vault, as on iOS (#446). Nothing reads these by position:
    // routes pick the screen, so the order is only what the bar shows.
    BottomNavItem(Screen.WOT, "WoT", NostrVaultIcons.TabWoT),
    // Media and Relay in one (iOS #443); the route keeps the Relay tab's name,
    // so notification routing still lands here.
    BottomNavItem(Screen.Dashboard, "Vault", NostrVaultIcons.TabVault),
)

@Composable
fun BottomNavBar(
    currentRoute: String?,
    activeAccountPubkey: String,
    activeAvatarUrl: String? = null,
    activeDisplayName: String? = null,
    isOwner: Boolean,
    /** 0 shown in full, 1 folded to the avatar + action cluster. Read in layout/draw only. */
    foldProgress: () -> Float = { 0f },
    hasUnreadDMs: Boolean = false,
    /** A joined group's voice room has someone in it (GroupLive): "Live" on the Messages tab. */
    messagesLive: Boolean = false,
    hasNewRelayActivity: Boolean = false,
    onNavigate: (Screen) -> Unit,
    onReselect: (Screen) -> Unit = {},
    onAccountSwitcher: () -> Unit,
    /** Hold the account picture (or slide) and pick an account. Null with one account. */
    onPickAccount: ((String) -> Unit)? = null,
    condensedActionIcon: ImageVector = NostrVaultIcons.Compose,
    /** Spoken name of the folded bar's action (iOS collapsedFABLabel). */
    condensedActionLabel: String = "Compose new post",
    condensedActionTint: Color? = null,
    /** Null hides the action: compose for a read-only sign-in. */
    onCondensedAction: (() -> Unit)? = {},
    onExpand: () -> Unit = {},
    /** Left of the avatar in the folded bar: music's now-playing disc (iOS CollapsedNowPlayingButton). */
    nowPlaying: @Composable () -> Unit = {},
    /** Hold the Feed tab and slide to a feed (iOS #239). Null keeps it a plain tab. */
    onPickFeedMode: ((FeedPick) -> Unit)? = null,
    /** Hold the Vault tab and slide to one of its pages (iOS #1505). Null keeps it a plain tab. */
    onPickVaultMode: ((com.nostrvault.data.model.VaultMode) -> Unit)? = null,
    /** Hold Messages or WoT and slide to a row (iOS #3024); the row's id. Null keeps a plain tab. */
    onPickMessages: ((String) -> Unit)? = null,
    onPickWot: ((String) -> Unit)? = null,
) {
    val colors = LocalNostrVaultColors.current
    val isOled = LocalOledMode.current

    Box(
        modifier = Modifier
            .fillMaxWidth()
            .navigationBarsPadding()
            // iOS: 16pt each side, sitting on the home-indicator inset.
            .padding(start = 16.dp, end = 16.dp, top = 4.dp, bottom = 4.dp),
        contentAlignment = Alignment.Center,
    ) {
        // Morph between the full 5-tab row and a condensed avatar + action
        // cluster, following the finger: one glass pill narrows from the full
        // width to the cluster's, the tabs fade out of it in the first part of
        // the fold and the cluster fades in over the last. Progress is read in
        // layout and draw only, so a drag re-lays-out the pill each frame and
        // never recomposes it. The side that is mostly hidden takes no taps:
        // read in [FoldTaps], so the halfway flip recomposes only that box,
        // never this bar or its tabs (iOS #1410).
        val progress by rememberUpdatedState(foldProgress)
        Layout(
            content = {
                // No accent wash: the iOS capsule is plain glass.
                Box(Modifier.glassPillBackground(isOled = isOled, accentColor = Color.Transparent, opaque = true))
                FoldTaps(blockedWhenFolded = true, progress = { progress() }) { ExpandedNavRow(
                    currentRoute = currentRoute,
                    primaryColor = colors.primary,
                    isOwner = isOwner,
                    activeAccountPubkey = activeAccountPubkey,
                    activeAvatarUrl = activeAvatarUrl,
                    activeDisplayName = activeDisplayName,
                    hasUnreadDMs = hasUnreadDMs,
                    messagesLive = messagesLive,
                    hasNewRelayActivity = hasNewRelayActivity,
                    onNavigate = onNavigate,
                    onReselect = onReselect,
                    onAccountSwitcher = onAccountSwitcher,
                    onPickAccount = onPickAccount,
                    onPickFeedMode = onPickFeedMode,
                    onPickVaultMode = onPickVaultMode,
                    onPickMessages = onPickMessages,
                    onPickWot = onPickWot,
                ) }
                FoldTaps(blockedWhenFolded = false, progress = { progress() }) { CondensedNavCluster(
                    isOwner = isOwner,
                    activeAccountPubkey = activeAccountPubkey,
                    activeAvatarUrl = activeAvatarUrl,
                    activeDisplayName = activeDisplayName,
                    showBadge = hasUnreadDMs || hasNewRelayActivity,
                    primaryColor = colors.primary,
                    actionIcon = condensedActionIcon,
                    actionLabel = condensedActionLabel,
                    actionTint = condensedActionTint ?: colors.primary,
                    onAction = onCondensedAction,
                    onExpand = onExpand,
                    onAccountSwitcher = onAccountSwitcher,
                    onPickAccount = onPickAccount,
                    nowPlaying = nowPlaying,
                ) }
            },
        ) { measurables, constraints ->
            val loose = constraints.copy(minWidth = 0, minHeight = 0)
            val expanded = measurables[1].measure(loose)
            val cluster = measurables[2].measure(loose)
            val p = progress().coerceIn(0f, 1f)
            val pillWidth = lerp(expanded.width, cluster.width, p)
            val pillHeight = lerp(expanded.height, cluster.height, p)
            val pill = measurables[0].measure(Constraints.fixed(pillWidth, pillHeight))
            // Fixed size whatever the fold: the floating-bar inset is measured
            // from this, and changing it per frame would re-pad every list.
            val width = maxOf(expanded.width, cluster.width)
            val height = maxOf(expanded.height, cluster.height)
            layout(width, height) {
                val pillX = (width - pillWidth) / 2
                val pillY = height - pillHeight
                pill.place(pillX, pillY)
                // A form faded out entirely is not placed, so it can't take a
                // tap meant for the other one or for the feed beside the pill.
                val expandedX = (width - expanded.width) / 2
                val expandedAlpha = (1f - p / 0.6f).coerceIn(0f, 1f)
                if (expandedAlpha > 0f) expanded.placeWithLayer(expandedX, height - expanded.height) {
                    alpha = expandedAlpha
                    // Clip the tabs to the narrowing pill, so none hang outside it.
                    clip = true
                    shape = PillWindow(insetX = (pillX - expandedX).toFloat(), top = (pillY - (height - expanded.height)).toFloat())
                }
                val q = ((p - 0.4f) / 0.6f).coerceIn(0f, 1f)
                if (q > 0f) cluster.placeWithLayer((width - cluster.width) / 2, height - cluster.height) {
                    alpha = q
                    scaleX = 0.85f + 0.15f * q
                    scaleY = 0.85f + 0.15f * q
                }
            }
        }
    }
}

/**
 * One form of the bar, taking no taps while the fold is mostly on the other
 * side. The only part of the bar that reads the fold in composition: the
 * halfway flip recomposes this box and nothing inside it.
 */
@Composable
private fun FoldTaps(blockedWhenFolded: Boolean, progress: () -> Float, content: @Composable () -> Unit) {
    val folded by remember { derivedStateOf { progress() > 0.5f } }
    Box(Modifier.blockedWhen(folded == blockedWhenFolded)) { content() }
}

private fun lerp(a: Int, b: Int, t: Float): Int = (a + (b - a) * t).roundToInt()

/** The narrowing pill, in the expanded row's own coordinates. */
private class PillWindow(private val insetX: Float, private val top: Float) : Shape {
    override fun createOutline(size: Size, layoutDirection: LayoutDirection, density: Density): Outline {
        val rect = Rect(insetX, top.coerceAtLeast(0f), size.width - insetX, size.height)
        return Outline.Rounded(RoundRect(rect, CornerRadius(rect.height / 2f)))
    }
}

@Composable
private fun ExpandedNavRow(
    currentRoute: String?,
    primaryColor: Color,
    isOwner: Boolean,
    activeAccountPubkey: String,
    activeAvatarUrl: String?,
    activeDisplayName: String?,
    hasUnreadDMs: Boolean,
    messagesLive: Boolean,
    hasNewRelayActivity: Boolean,
    onNavigate: (Screen) -> Unit,
    onReselect: (Screen) -> Unit,
    onAccountSwitcher: () -> Unit,
    onPickAccount: ((String) -> Unit)? = null,
    onPickFeedMode: ((FeedPick) -> Unit)? = null,
    onPickVaultMode: ((com.nostrvault.data.model.VaultMode) -> Unit)? = null,
    onPickMessages: ((String) -> Unit)? = null,
    onPickWot: ((String) -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    // The glass pill is drawn by BottomNavBar, behind both forms.
    Row(
        modifier = modifier
            .fillMaxWidth()
            .padding(horizontal = 8.dp, vertical = 4.dp),
        horizontalArrangement = Arrangement.SpaceEvenly,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        for (item in bottomNavItems) {
            val isProfileTab = item.screen == Screen.Profile
            val selected = if (isProfileTab) {
                // Only the tab: a pushed profile (someone else's, or yours
                // opened from a note) leaves it unselected, so a tap goes home.
                currentRoute == PROFILE_TAB_ROUTE
            } else {
                currentRoute == item.screen.route
            }

            if (isProfileTab) {
                ProfileTab(
                    selected = selected,
                    selectedColor = primaryColor,
                    isOwner = isOwner,
                    activeAccountPubkey = activeAccountPubkey,
                    activeAvatarUrl = activeAvatarUrl,
                    activeDisplayName = activeDisplayName,
                    // Messages have their own tab and dot.
                    showBadge = false,
                    onClick = {
                        if (selected) {
                            onReselect(Screen.Profile)
                        } else {
                            onNavigate(Screen.Profile)
                        }
                    },
                    onLongClick = onAccountSwitcher,
                    onPickAccount = onPickAccount,
                    modifier = Modifier.weight(1f),
                )
            } else {
                val onTabClick = {
                    if (selected) {
                        onReselect(item.screen)
                    } else {
                        onNavigate(item.screen)
                    }
                }
                NavTab(
                    icon = item.icon,
                    label = item.label,
                    selected = selected,
                    selectedColor = primaryColor,
                    showBadge = (item.screen == Screen.Dashboard && hasNewRelayActivity) ||
                        (item.screen == Screen.DMInbox && hasUnreadDMs),
                    live = item.screen == Screen.DMInbox && messagesLive,
                    onClick = onTabClick,
                    hold = when (item.screen) {
                        Screen.Feed -> onPickFeedMode?.let { TabHold.Feed(it) }
                        Screen.Dashboard -> onPickVaultMode?.let { TabHold.Vault(it) }
                        Screen.DMInbox -> onPickMessages?.let { TabHold.Messages(it) }
                        Screen.WOT -> onPickWot?.let { TabHold.Wot(it) }
                        else -> null
                    },
                    // The return pill's arrow points here.
                    modifier = Modifier.weight(1f).then(
                        when (item.screen) {
                            Screen.Dashboard -> Modifier.vaultAnchor()
                            Screen.DMInbox -> Modifier.messagesAnchor()
                            else -> Modifier
                        },
                    ),
                )
            }
        }
    }
}

/**
 * Collapsed form of the nav bar shown while scrolling the feed: the bar
 * distills to "who am I" (avatar — tap to expand, long-press to switch
 * accounts) plus the single most likely action (compose). Mirrors iOS's
 * collapsedContent.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun CondensedNavCluster(
    isOwner: Boolean,
    activeAccountPubkey: String,
    activeAvatarUrl: String?,
    activeDisplayName: String?,
    showBadge: Boolean,
    primaryColor: Color,
    actionIcon: ImageVector,
    actionLabel: String,
    actionTint: Color,
    onAction: (() -> Unit)?,
    onExpand: () -> Unit,
    onAccountSwitcher: () -> Unit,
    onPickAccount: ((String) -> Unit)? = null,
    nowPlaying: @Composable () -> Unit,
    modifier: Modifier = Modifier,
) {
    val haptic = LocalHapticFeedback.current
    Row(
        modifier = modifier
            .padding(6.dp),
        horizontalArrangement = Arrangement.spacedBy(16.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        // Music or a minimized live stream: play/pause, left of the avatar.
        nowPlaying()

        // Avatar — tap to expand the bar, long-press to switch accounts. The
        // clip is on the avatar, not this Box, so the dot's glow isn't cut off.
        Box {
            Box(
                modifier = Modifier
                    .clip(CircleShape)
                    .accountHold(
                        onPickAccount = onPickAccount,
                        onClick = onExpand,
                        onLongClick = {
                            haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                            onAccountSwitcher()
                        },
                    )
                    .semantics {
                        if (showBadge) stateDescription = "New activity"
                    }
                    .zapFlightOrigin()
                    .size(36.dp)
                    .clip(CircleShape)
                    .background(SecondaryGroupedBg)
                    .border(width = 2.dp, color = primaryColor.copy(alpha = 0.6f), shape = CircleShape),
                contentAlignment = Alignment.Center,
            ) {
                // iOS: a 36pt avatar under an accent ring at 60%, 2pt.
                AvatarImage(
                    url = activeAvatarUrl,
                    pubkey = activeAccountPubkey,
                    size = 36.dp,
                    displayName = activeDisplayName,
                )
            }
            NewsDot(
                isShown = showBadge,
                size = 11.dp,
                modifier = Modifier.align(Alignment.TopEnd).offset(x = 3.dp, y = (-3).dp),
            )
        }

        // Contextual action — compose, or the Vault Dashboard on the Vault
        // tab (icon + tint supplied by the caller).
        if (onAction != null) {
            Box(
                modifier = Modifier
                    .size(36.dp)
                    .clip(CircleShape)
                    .background(actionTint.copy(alpha = 0.15f))
                    .combinedClickableCompat(onClick = onAction),
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    imageVector = actionIcon,
                    contentDescription = actionLabel,
                    tint = actionTint,
                    modifier = Modifier.size(18.dp),
                )
            }
        }
    }
}

@Composable
private fun NavTab(
    icon: ImageVector,
    label: String,
    selected: Boolean,
    selectedColor: Color,
    showBadge: Boolean = false,
    /** A group voice room is live: a "Live" capsule takes the dot's place (GroupLive). */
    live: Boolean = false,
    onClick: () -> Unit,
    /** The Feed, Messages, WoT and Vault tabs: hold to open their menu, slide, let go to pick. */
    hold: TabHold? = null,
    modifier: Modifier = Modifier,
) {
    val menuOpen = hold?.isOpen == true
    val pressed = hold?.isPressed == true
    // Only a tab with a menu changes size: smaller under the finger, larger
    // while its menu is open; a selected tab is marked by colour and weight.
    // Kept as State and read in the layer block, so the spring redraws the
    // icon without recomposing the tab each frame.
    val scale = animateFloatAsState(
        targetValue = when {
            menuOpen -> ShellMotion.scale(DockHold.OPEN_SCALE)
            pressed -> ShellMotion.scale(DockHold.PRESSED_SCALE)
            else -> 1.0f
        },
        animationSpec = Motion.custom(200, 0.7f),
        label = "tabScale",
    )
    val view = LocalView.current
    val coords = remember { arrayOfNulls<LayoutCoordinates>(1) }
    val currentOnClick by rememberUpdatedState(onClick)
    val currentHold by rememberUpdatedState(hold)
    val gesture = if (hold != null) {
        Modifier
            .onGloballyPositioned { coords[0] = it }
            .tabHoldGesture(hold, coordinates = { coords[0] }, view = view, onTap = { currentOnClick() }, current = { currentHold })
            .semantics {
                role = Role.Tab
                onClick(label = null) { currentOnClick(); true }
                stateDescription = listOfNotNull(hold.shownName, if (live) "Live" else null, if (showBadge) "New activity" else null).joinToString(", ")
                // One action per menu row, as iOS's accessibilityActions.
                customActions = hold.actions { currentHold }
            }
    } else {
        Modifier
            .semantics {
                role = Role.Tab
                if (showBadge) stateDescription = "New activity"
            }
            .combinedClickableCompat(onClick = onClick)
    }

    // The dot sits outside the clipped Column so its glow isn't cut off.
    Box(modifier) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .clip(CircleShape)
                .then(gesture)
                .padding(vertical = 6.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Icon(
                imageVector = icon,
                contentDescription = label,
                tint = if (selected) selectedColor else Ink,
                // iOS: a 20pt symbol in a 24pt frame. A Material icon keeps
                // a 2dp margin inside its box, so 24dp draws the same glyph.
                modifier = Modifier
                    .size(24.dp)
                    .graphicsLayer { scaleX = scale.value; scaleY = scale.value },
            )
            Text(
                text = label,
                fontSize = 10.sp,
                fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                color = if (selected) selectedColor else Ink,
            )
        }
        // On the icon's top-right corner: the icon is 24dp wide, centred, 6dp down.
        NewsDot(
            isShown = showBadge && !live,
            modifier = Modifier.align(Alignment.TopCenter).offset(x = 10.dp, y = 3.dp),
        )
        com.nostrvault.ui.components.LiveTabBadge(
            isShown = live,
            modifier = Modifier.align(Alignment.TopCenter).offset(x = 14.dp, y = 1.dp),
        )
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun ProfileTab(
    selected: Boolean,
    selectedColor: Color,
    isOwner: Boolean,
    activeAccountPubkey: String,
    activeAvatarUrl: String?,
    activeDisplayName: String?,
    showBadge: Boolean = false,
    onClick: () -> Unit,
    onLongClick: () -> Unit,
    onPickAccount: ((String) -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    val haptic = LocalHapticFeedback.current

    Column(
        modifier = modifier
            .clip(CircleShape)
            .semantics {
                role = Role.Tab
            }
            .accountHold(
                onPickAccount = onPickAccount,
                onClick = onClick,
                onLongClick = {
                    haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                    onLongClick()
                },
            )
            .padding(vertical = 6.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        // Avatar with ring: accent at 2pt when selected, white 50% at 1pt when not (iOS).
        Box {
            Box(
                modifier = Modifier
                    .zapFlightOrigin()
                    .size(24.dp)
                    .clip(CircleShape)
                    .background(SecondaryGroupedBg)
                    .border(
                        width = if (selected) 2.dp else 1.dp,
                        color = if (selected) selectedColor else Ink.copy(alpha = 0.5f),
                        shape = CircleShape,
                    ),
                contentAlignment = Alignment.Center,
            ) {
                AvatarImage(
                    url = activeAvatarUrl,
                    pubkey = activeAccountPubkey,
                    size = 24.dp,
                    displayName = activeDisplayName,
                )
            }
            if (showBadge) {
                Box(
                    modifier = Modifier
                        .size(8.dp)
                        .align(Alignment.TopEnd)
                        .offset(x = 2.dp, y = (-2).dp)
                        .background(ErrorRed, CircleShape),
                )
            }
        }
        Text(
            text = "Profile",
            fontSize = 10.sp,
            fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
            color = if (selected) selectedColor else Ink,
        )
    }
}

/**
 * Compatibility wrapper for combinedClickable that only uses onClick
 * (no long-press) — avoids the ExperimentalFoundationApi for non-profile tabs.
 */
@OptIn(ExperimentalFoundationApi::class)
private fun Modifier.combinedClickableCompat(
    onClick: () -> Unit,
): Modifier = this.combinedClickable(onClick = onClick)

/**
 * The account picture's gesture: with [onPickAccount] set (always, in the
 * app: the menu has App settings and Mesh settings above the accounts) a hold
 * or a slight slide opens the account menu (the dock engine); otherwise a tap
 * and a long press, as before.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun Modifier.accountHold(
    onPickAccount: ((String) -> Unit)?,
    onClick: () -> Unit,
    onLongClick: () -> Unit,
): Modifier {
    if (onPickAccount == null) return combinedClickable(onClick = onClick, onLongClick = onLongClick)
    val view = LocalView.current
    val coords = remember { arrayOfNulls<LayoutCoordinates>(1) }
    val currentOnClick by rememberUpdatedState(onClick)
    val hold = TabHold.Accounts(onPickAccount)
    val currentHold by rememberUpdatedState<TabHold?>(hold)
    // Read in the layer block, not here, so the spring doesn't recompose the
    // Profile tab (or the folded cluster that shares this) every frame.
    val scale = animateFloatAsState(
        targetValue = when {
            AccountTabPicker.menu.isOpen -> ShellMotion.scale(DockHold.OPEN_SCALE)
            AccountTabPicker.menu.isPressed -> ShellMotion.scale(DockHold.PRESSED_SCALE)
            else -> 1f
        },
        animationSpec = Motion.custom(200, 0.7f),
        label = "accountScale",
    )
    return this
        .graphicsLayer { scaleX = scale.value; scaleY = scale.value }
        .onGloballyPositioned { coords[0] = it }
        .tabHoldGesture(hold, coordinates = { coords[0] }, view = view, onTap = { currentOnClick() }, current = { currentHold })
        .semantics {
            onClick(label = null) { currentOnClick(); true }
            customActions = hold.actions { currentHold }
        }
}

/**
 * What the nav host reads from the profile map: the account roster and the
 * active account's picture and name. Equal after a write to anyone else's
 * profile, so the host's `derivedStateOf` of it lets the host and this bar
 * skip that write. Before, the host read the whole map and redrew on every
 * profile batch, an in-app alert's author among them (11/19).
 */
internal data class NavBarAccounts(
    val accounts: List<com.nostrvault.ui.components.AccountInfo>,
    val avatarUrl: String?,
    val displayName: String?,
)

internal fun navBarAccounts(
    config: com.nostrvault.relay.HavenConfig,
    profiles: Map<String, com.nostrvault.data.model.FeedProfile>,
    unread: com.nostrvault.data.model.AccountUnread,
    activeHex: String,
): NavBarAccounts {
    val active = profiles[activeHex]
    return NavBarAccounts(
        com.nostrvault.ui.components.buildAccountInfos(config, profiles, includeWhitelisted = true, unread = unread),
        active?.pictureURL,
        active?.bestName,
    )
}

/**
 * Quick taps on one tab (Logen 26353911). Tapping the tab you are on scrolls
 * its list to the top, as before; a third tap in a row, each within
 * [TAP_GAP_MS] of the last, is a triple-tap: Feed goes to the Following feed
 * and Vault to its main page, both at the top. The count starts over after a
 * triple-tap, after a pause, or on another tab.
 */
internal class TabTapCounter(private val gapMs: Long = TAP_GAP_MS) {
    private var last: Screen? = null
    private var at = 0L
    private var count = 0

    /** Counts a tap on [screen] at [nowMs]; true when it makes a triple-tap. */
    fun tap(screen: Screen, nowMs: Long): Boolean {
        count = if (screen == last && nowMs - at <= gapMs) count + 1 else 1
        last = screen
        at = nowMs
        if (count < 3) return false
        count = 0
        return true
    }

    companion object {
        /** Longest pause between two taps of one triple-tap. */
        const val TAP_GAP_MS = 400L
    }
}

/**
 * A Vault triple-tap's "and at the top": the main Vault list may not be on
 * screen yet when it is asked for (another page was showing), so the request
 * waits here until that list takes it.
 */
internal object VaultTopRequest {
    var pending by mutableStateOf(false)
}
