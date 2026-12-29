package com.nostrvault.ui.screens

import androidx.compose.material.icons.filled.Bookmark
import androidx.compose.material.icons.outlined.EmojiEmotions
import kotlinx.coroutines.flow.filterNotNull
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.CircleShape
import com.nostrvault.ui.navigation.DockHoldMenuRow
import com.nostrvault.ui.navigation.DockHoldRow
import com.nostrvault.ui.navigation.DockMenuDivider
import com.nostrvault.ui.navigation.DockMenuPopup
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import com.nostrvault.data.model.VaultDots
import com.nostrvault.data.model.VaultActivity
import com.nostrvault.data.model.VaultMode
import com.nostrvault.data.model.VaultNoteScope
import com.nostrvault.relay.LogStore
import com.nostrvault.relay.RelayForegroundService
import com.nostrvault.service.FeedService
import com.nostrvault.tutorials.TutorialCenter
import com.nostrvault.tutorials.TutorialContent
import com.nostrvault.tutorials.TutorialID
import com.nostrvault.tutorials.tutorialAnchor
import com.nostrvault.ui.components.GlassPill
import com.nostrvault.ui.components.chromeFold
import com.nostrvault.ui.navigation.DockLayoutStore
import com.nostrvault.ui.navigation.Screen
import com.nostrvault.ui.navigation.VaultSearchRequest
import com.nostrvault.ui.navigation.VaultSection
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.screens.dashboard.DashboardScreen
import com.nostrvault.ui.screens.dashboard.DashboardViewModel
import com.nostrvault.ui.screens.dashboard.VaultDashboardSheet
import com.nostrvault.ui.screens.vault.LocalOpenVaultSearch
import com.nostrvault.ui.screens.vault.VaultSearchScreen

/**
 * The Vault tab: what used to be the Media and Relay tabs, in one (iOS
 * VaultTabView, #443). The relay half lists Notes, Articles, Highlights,
 * Likes, Zaps and Followers; the Media half is the Blossom gallery. The
 * pill at the top left switches between them and ends with the Vault
 * Dashboard, which this tab presents over either half.
 *
 * Only the half on screen is composed. Both view models live as long as the
 * tab, and the saveable state holder keeps each half's scroll position, so
 * switching back lands where you were.
 */
@Composable
fun VaultTabScreen(
    onNavigate: (Screen) -> Unit,
    onNoteClick: (String) -> Unit,
    onArticleClick: (String) -> Unit,
    onProfileClick: (String) -> Unit,
    onMediaClick: (Int) -> Unit,
    logStore: LogStore,
    feedService: FeedService,
    viewModel: DashboardViewModel = hiltViewModel(),
    activity: VaultActivityViewModel = hiltViewModel(),
) {
    // The part on show survives Android killing the app (the photo picker
    // opened from Media is the usual case): restored before anything reads
    // it, so Media composes first and its picker gets the result. A route
    // that picked one in this process wins; see VaultSection.restore.
    var restored = true
    val savedHalf = rememberSaveable {
        restored = false
        mutableStateOf(savedPart(VaultSection.showsMedia.value, VaultSection.showsActivity.value))
    }
    if (restored) remember { VaultSection.restore(media = savedHalf.value == MEDIA_PART, activity = savedHalf.value == ACTIVITY_PART) }
    val showsMedia by VaultSection.showsMedia.collectAsState()
    val showsActivity by VaultSection.showsActivity.collectAsState()
    val showsEmoji by VaultSection.showsEmoji.collectAsState()
    SideEffect { savedHalf.value = savedPart(showsMedia, showsActivity) }
    val halves = rememberSaveableStateHolder()
    var showDashboard by remember { mutableStateOf(false) }
    val openDashboard: () -> Unit = {
        viewModel.loadStats()
        showDashboard = true
    }

    // The relay half's connection and follower ledger serve both halves (the
    // pill's dot shows on Media too), so they follow the tab, not the half:
    // flipping halves doesn't re-send subscriptions or restart the poll.
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) {
        viewModel.onResume()
        activity.refresh()
    }
    val lifecycleOwner = LocalLifecycleOwner.current
    LaunchedEffect(lifecycleOwner) {
        // Every minute while the tab is on screen and the app is in front.
        lifecycleOwner.repeatOnLifecycle(Lifecycle.State.RESUMED) { viewModel.pollFollowers() }
    }

    // The Vault tab's red dot (iOS #476): tapping in while it shows opens the
    // list it's for, and a list stops counting as new once it's on screen
    // with this tab in front. Nothing is marked while a tap in is still on
    // its way to the new list, so the list it left keeps its dot.
    val lifecycleState by lifecycleOwner.lifecycle.currentStateFlow.collectAsState()
    val opensNewActivity by VaultSection.opensNewActivity.collectAsState()
    val relayNews by RelayForegroundService.newActivityModes.collectAsState()
    val viewMode by viewModel.viewMode.collectAsState()
    val noteScope by viewModel.noteScope.collectAsState()
    val showing = when {
        showsEmoji -> VaultMode.EMOJI
        !showsMedia && showsActivity -> VaultMode.ACTIVITY
        else -> VaultMode.of(showsMedia, viewMode, noteScope)
    }
    LaunchedEffect(opensNewActivity) {
        if (!opensNewActivity) return@LaunchedEffect
        VaultMode.opening(RelayForegroundService.newActivityModes.value, showing)?.let(viewModel::selectMode)
        VaultSection.openedNewActivity()
    }
    // The Vault tab's hold menu (iOS #1505): the page showing gets the
    // tick, the lists' dots ride along, and a pick parked before this tab
    // was built (a first visit) is applied now.
    LaunchedEffect(showing) { com.nostrvault.ui.navigation.VaultTabPicker.shownMode = showing }
    val pickerDots by viewModel.newModes.collectAsState()
    LaunchedEffect(pickerDots) { com.nostrvault.ui.navigation.VaultTabPicker.listDots = pickerDots }
    LaunchedEffect(Unit) {
        com.nostrvault.ui.navigation.VaultTabPicker.request.filterNotNull().collect { picked ->
            com.nostrvault.ui.navigation.VaultTabPicker.request.value = null
            if (picked == VaultMode.ACTIVITY) VaultSection.showActivity() else viewModel.selectMode(picked)
        }
    }
    val modeInSight = showing.takeIf { lifecycleState.isAtLeast(Lifecycle.State.RESUMED) && !opensNewActivity }
    LaunchedEffect(modeInSight, relayNews) {
        modeInSight?.let(RelayForegroundService::markRelayViewed)
        // The dot lights only for what comes after this visit (per account).
        modeInSight?.let(activity::recordVisit)
    }

    // The "Recent" list (iOS #506): new follows from the follower ledger join
    // it; while it is on screen it clears every list's dot, Followers' too;
    // arriving and leaving move its since-last-visit mark.
    val followerSnapshot by viewModel.followerSnapshot.collectAsState()
    // Keyed on the account too: a switch empties the list's follows, so the
    // snapshot on hand (null or the new account's) is applied again after it,
    // whichever of the two view models heard the switch first (V-D6).
    val activityOwner by activity.activeHex.collectAsState()
    LaunchedEffect(followerSnapshot, activityOwner) { activity.setFollowers(followerSnapshot) }
    val activityInSight = modeInSight == VaultMode.ACTIVITY
    val listDots by viewModel.newModes.collectAsState()
    LaunchedEffect(activityInSight, followerSnapshot, listDots) {
        if (!activityInSight) return@LaunchedEffect
        activity.markFollowersSeen()
        viewModel.markAllListsViewed()
        viewModel.refreshFollowers()
    }
    var activityWasInSight by remember { mutableStateOf(false) }
    LaunchedEffect(activityInSight) {
        if (activityInSight) activity.visit(arriving = true) else if (activityWasInSight) activity.visit(arriving = false)
        activityWasInSight = activityInSight
    }

    // The folded bar's corner button opens the Vault Dashboard (iOS parity).
    LaunchedEffect(Unit) { feedService.relayDashboardRequest.collect { openDashboard() } }
    // Your Vault starts the first time the Vault tab shows, on either half
    // (after Fill your vault; see TutorialProgress), and again when a status
    // changes quietly. Each half carries its pill and Vault button.
    val tutorialRevision by TutorialCenter.revision.collectAsState()
    LaunchedEffect(tutorialRevision) {
        TutorialCenter.startIfEligible(TutorialID.VAULT, viewModel.nostrService.activeHexPubkey)
    }

    // Vault in Your Pocket's cards are on the dashboard: open it for them, on
    // whichever half you're on (Your Vault's "Next", or a replay).
    val activeTutorial by TutorialCenter.active.collectAsState()
    LaunchedEffect(activeTutorial) {
        if (activeTutorial == TutorialID.POCKET_RELAY && !showDashboard) openDashboard()
    }

    // The Vault's search (iOS VaultSearchBar): over the Vault list and the
    // relay's lists, not Media. Kept across a note or profile it opens.
    var searchOpen by rememberSaveable { mutableStateOf(false) }
    // "3 in your Vault" on the WoT page's search: open here on the same words.
    val askedSearch by VaultSearchRequest.pending.collectAsState()
    LaunchedEffect(askedSearch) { if (askedSearch != null) searchOpen = true }
    val openSearch: (() -> Unit)? = if (showsMedia || showsEmoji) null else ({ searchOpen = true })
    val dock = DockLayoutStore.get(LocalContext.current).layout
    val openSettings: (() -> Unit)? = if (dock.needsSettingsInVault) ({ onNavigate(Screen.Settings) }) else null
    CompositionLocalProvider(LocalOpenVaultSearch provides openSearch, LocalVaultAppSettings provides openSettings) {
    if (showsEmoji) {
        halves.SaveableStateProvider("emoji") {
            val newModes by viewModel.newModes.collectAsState()
            com.nostrvault.ui.screens.emoji.EmojiVaultScreen(
                modePill = {
                    VaultModePill(
                        mode = VaultMode.EMOJI,
                        zapsOnly = com.nostrvault.ui.theme.LocalZapsOnlyMode.current,
                        newModes = newModes,
                        onSelect = viewModel::selectMode,
                        // This page has no Vault button.
                        onOpenDashboard = openDashboard,
                    )
                },
                onProfileClick = onProfileClick,
            )
        }
    } else if (searchOpen && !showsMedia) {
        VaultSearchScreen(
            nostrService = viewModel.nostrService,
            feedService = feedService,
            onProfileClick = onProfileClick,
            onNoteClick = onNoteClick,
            onArticleClick = onArticleClick,
            onClose = { searchOpen = false },
        )
    } else if (!showsMedia && showsActivity) {
        halves.SaveableStateProvider("activity") {
            VaultActivityScreen(
                activity = activity,
                zapsOnly = com.nostrvault.ui.theme.LocalZapsOnlyMode.current,
                // Seeing "Recent" sees every list, so it marks none of them new.
                newModes = emptySet(),
                dashboardColor = vaultButtonColor(),
                onSelect = viewModel::selectMode,
                onOpenDashboard = openDashboard,
                onOpenLine = { line, forOtherAccount ->
                    val id = line.openId
                    when {
                        id != null && activity.kindOf(id) == VaultNoteScope.ARTICLE_KIND -> onArticleClick(id)
                        id != null -> onNoteClick(id)
                        // Several followed you that day: the Followers list.
                        // (Another account's Followers list is not this one: open the newest.)
                        line.kind == VaultActivity.Kind.FOLLOW && line.actors.size > 1 && !forOtherAccount -> viewModel.selectMode(VaultMode.FOLLOWERS)
                        else -> line.actors.firstOrNull()?.let(onProfileClick)
                    }
                },
            )
        }
    } else if (showsMedia) {
        halves.SaveableStateProvider("media") {
            val newModes by viewModel.newModes.collectAsState()
            MediaGalleryScreen(
                feedService = feedService,
                onMediaClick = onMediaClick,
                onNoteClick = onNoteClick,
                onOpenDashboard = openDashboard,
                modePill = {
                    VaultModePill(
                        mode = VaultMode.MEDIA,
                        zapsOnly = com.nostrvault.ui.theme.LocalZapsOnlyMode.current,
                        newModes = newModes,
                        onSelect = viewModel::selectMode,
                        modifier = Modifier.tutorialAnchor(TutorialContent.VAULT_MODES),
                    )
                },
                dashboardColor = vaultButtonColor(),
            )
        }
    } else {
        halves.SaveableStateProvider("relay") {
            DashboardScreen(
                onNoteClick = onNoteClick,
                onArticleClick = onArticleClick,
                onProfileClick = onProfileClick,
                feedService = feedService,
                onOpenDashboard = openDashboard,
                viewModel = viewModel,
                accountRow = { VaultPageChipRow(activity, viewModel) },
                openAs = activity::openLineAs,
            )
        }
    }
    }

    if (showDashboard) {
        VaultDashboardSheet(
            viewModel = viewModel,
            logStore = logStore,
            onNavigate = onNavigate,
            onDismiss = { showDashboard = false },
        )
    }
}

/**
 * The colour of every button that opens the Vault Dashboard (Vault tab corner,
 * Media half, folded bar): the app accent, never a status light. The dashboard
 * itself shows the relay's health; colouring the button by connection painted
 * it red on a normal launch, before the built-in relay was up (Logen,
 * 2026-12-09; Apple twin #3441).
 */
@Composable
fun vaultButtonColor(): Color = com.nostrvault.ui.theme.LocalNostrVaultColors.current.primary

private const val ACTIVITY_PART = "activity"
private const val RELAY_PART = "relay"
private const val MEDIA_PART = "media"

/** The part of the tab on show, as saved across Android killing the app. */
private fun savedPart(showsMedia: Boolean, showsActivity: Boolean): String = when {
    showsMedia -> MEDIA_PART
    showsActivity -> ACTIVITY_PART
    else -> RELAY_PART
}

internal val VaultMode.icon: ImageVector
    get() = when (this) {
        VaultMode.ACTIVITY -> NostrVaultIcons.Activity
        VaultMode.NOTES -> NostrVaultIcons.Document
        VaultMode.ARTICLES -> NostrVaultIcons.Articles
        VaultMode.HIGHLIGHTS -> NostrVaultIcons.Highlights
        VaultMode.MEDIA -> NostrVaultIcons.TabMedia
        VaultMode.EMOJI -> androidx.compose.material.icons.Icons.Outlined.EmojiEmotions
        VaultMode.LIKES -> NostrVaultIcons.HeartFilled
        VaultMode.ZAPS -> NostrVaultIcons.Zap
        VaultMode.BOOKMARKS -> androidx.compose.material.icons.Icons.Filled.Bookmark
        VaultMode.FOLLOWERS -> NostrVaultIcons.People
    }

/** Opens Settings from the page's menu; null while Profile, its usual place, is in the dock. */
private val LocalVaultAppSettings = staticCompositionLocalOf<(() -> Unit)?> { null }

/**
 * The Vault tab's mode picker, built like the Feed tab's `Following ▾`: the
 * mode's icon with the relay's health dot, its name, and a chevron. The menu
 * lists the modes, then Messages (a full page, with its unread count; it left
 * the toolbar, Logen 2026-11-03). The Vault Dashboard is the page's own button
 * (Logen, 2026-12-23); the menu ends with it only where the page has none.
 * Lists with something new say "New" in the menu; the bottom bar's Vault tab
 * carries the dot.
 * Port of iOS VaultModePill.
 */
@Composable
internal fun VaultModePill(
    mode: VaultMode,
    zapsOnly: Boolean,
    newModes: Set<VaultMode>,
    onSelect: (VaultMode) -> Unit,
    modifier: Modifier = Modifier,
    /** Set on a page with no Vault button: the menu is the way to the dashboard. */
    onOpenDashboard: (() -> Unit)? = null,
) {
    var expanded by remember { mutableStateOf(false) }
    // The lists' own dots, and what others sent that lit the Vault tab's dot.
    val relayNews by RelayForegroundService.newActivityModes.collectAsState()
    val allNew = newModes + relayNews.filterNot { zapsOnly && it == VaultMode.LIKES }
    val newElsewhere = VaultDots.hasNewElsewhere(allNew, mode)
    Box(modifier) {
        GlassPill(
            horizontalArrangement = Arrangement.Start,
            modifier = Modifier
                .clip(CircleShape)
                .clickable(onClickLabel = "Switch Vault lists") { expanded = true }
                .semantics {
                    contentDescription = "Vault: ${mode.displayName}"
                    if (newElsewhere) stateDescription = "New activity"
                },
        ) {
            Box(modifier = Modifier.size(30.dp), contentAlignment = Alignment.Center) {
                Icon(mode.icon, contentDescription = null, tint = PrimaryText, modifier = Modifier.size(18.dp))
            }
            Box(Modifier.chromeFold(leadingGap = 6.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(mode.displayName, color = PrimaryText, fontSize = 17.sp, fontWeight = FontWeight.Bold, maxLines = 1)
                    Spacer(Modifier.width(2.dp))
                    Icon(NostrVaultIcons.ChevronDown, contentDescription = null, tint = PrimaryText, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(6.dp))
                }
            }
        }

        // The dock hold menu's look (DockMenuPopup), as the feed header's list
        // (#2234): a red dot on a list with something new, the way the Vault
        // tab's hold menu marks them, and Messages with its unread count.
        DockMenuPopup(expanded = expanded, onDismiss = { expanded = false }, closeLabel = "Close Vault lists") {
            VaultMode.menu(zapsOnly).forEach { m ->
                DockHoldMenuRow(
                    spec = DockHoldRow(m.icon, m.displayName, current = m == mode, hasNews = m in allNew),
                    hovered = false,
                    onClick = {
                        expanded = false
                        // "Recent" is the tab's own list, not one of the relay
                        // half's; every other pick leaves it.
                        if (m == VaultMode.ACTIVITY) VaultSection.showActivity() else onSelect(m)
                    },
                )
            }
            if (onOpenDashboard != null) {
                DockMenuDivider()
                DockHoldMenuRow(
                    spec = DockHoldRow(NostrVaultIcons.TabVault, "Vault Dashboard", current = false),
                    hovered = false,
                    onClick = {
                        expanded = false
                        onOpenDashboard()
                    },
                )
            }
            LocalVaultAppSettings.current?.let { open ->
                DockMenuDivider()
                DockHoldMenuRow(
                    spec = DockHoldRow(NostrVaultIcons.Settings, "App settings", current = false),
                    hovered = false,
                    onClick = {
                        expanded = false
                        open()
                    },
                )
            }
        }
    }
}
