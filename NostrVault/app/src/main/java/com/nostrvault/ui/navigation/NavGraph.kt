package com.nostrvault.ui.navigation

import com.nostrvault.ui.components.ZapFlightStage
import com.nostrvault.ui.components.ScrollChrome
import com.nostrvault.ui.components.chromeFold
import com.nostrvault.ui.components.FoldBlocked
import com.nostrvault.ui.components.rememberScrollChromeConnection
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.animation.*
import androidx.compose.animation.core.FiniteAnimationSpec
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.dp
import androidx.navigation.NavBackStackEntry
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.currentBackStackEntryAsState
import androidx.navigation.compose.rememberNavController
import com.nostrvault.ui.theme.AppPalette
import com.nostrvault.ui.theme.Motion
import com.nostrvault.ui.theme.ShellMotion
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.relay.RelayForegroundService
import com.nostrvault.service.FeedService
import com.nostrvault.service.NostrService
import com.nostrvault.ui.components.AccountInfo
import com.nostrvault.ui.components.buildAccountInfos
import com.nostrvault.ui.components.AccountSwitcherSheet
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.relay.LogStore
import com.nostrvault.ui.screens.*
import kotlinx.coroutines.flow.StateFlow

/**
 * Page transitions take the shared motion vocabulary: a lateral tab switch is a
 * `toggle` (the same token the gallery's grid/list switch uses, so switching
 * tabs and switching modes feel like the same gesture), and a hierarchical push
 * is a `fade`.
 */
internal fun <T> tabMotion(): FiniteAnimationSpec<T> = Motion.toggle()
internal fun <T> pushMotion(): FiniteAnimationSpec<T> = Motion.fade()

/** The dock's five screens. Navigating between any two of these is a
 *  lateral "tab switch" (fade-through) rather than a hierarchical push. */
private val TOP_LEVEL_ROUTES = DockScreen.entries.map { it.route }.toSet()

/**
 * Where the bottom bar shows: the tabs, and the screens iOS pushes inside a
 * tab (a note, a profile, an article, a follow list), so a tab is one tap
 * away from a thread as on the iPhone. Sheets on iOS (compose, settings,
 * messages, a hashtag) cover it. A pushed profile also lets the Profile tab
 * take you back to your own from someone else's.
 */
private val BOTTOM_BAR_ROUTES = TOP_LEVEL_ROUTES + setOf(
    Screen.Profile.route,
    Screen.NoteDetail.route,
    Screen.ArticleReader.route,
    Screen.AddressLink.route,
    Screen.FollowList.route,
)

internal fun showsBottomBar(route: String?): Boolean = route in BOTTOM_BAR_ROUTES

/** The mini player shows only where the bottom bar does: the tabs, by the
 *  floating buttons, and the screens pushed inside a tab. As iOS, where it
 *  rides in the tab bar's own inset, so every sheet (compose, settings,
 *  messages, a hashtag, the wallet, the media viewer) covers it. Playback
 *  goes on while it is hidden. */
internal fun showsMiniPlayer(route: String?): Boolean = showsBottomBar(route)

/** Tabs whose pushed screens count as inside them, as an iOS tab's own
 *  NavigationStack: over a note opened from the Feed or the Vault that tab
 *  stays lit, and tapping it goes back to it (then to the top). */
private val STACK_TABS = setOf(Screen.Feed.route, Screen.Dashboard.route)

/** The route the bottom bar lights for a back stack, bottom to top: the tab
 *  on screen, or the Feed or Vault tab a pushed screen was opened from. */
internal fun selectedTabRoute(stack: List<String?>): String? {
    val top = stack.lastOrNull()
    if (top in TOP_LEVEL_ROUTES) return top
    val owner = stack.lastOrNull { it in TOP_LEVEL_ROUTES }
    if (owner in STACK_TABS) return owner
    // Someone's profile is people, so the WoT tab lights for it (Logen
    // 2026-12-02; it lit Search before Messages took that slot).
    return if (top == Screen.Profile.route) Screen.WOT.route else top
}

/** True when a tap on [tab] goes back to it: it is lit, but a screen opened
 *  from it is on top. */
internal fun tabTapGoesBack(tab: String, stack: List<String?>): Boolean =
    tab in STACK_TABS && stack.lastOrNull() != tab && selectedTabRoute(stack) == tab

/** True when both ends of the transition are top-level tabs. */
internal fun AnimatedContentTransitionScope<NavBackStackEntry>.isTabSwitch(): Boolean {
    val from = initialState.destination.route
    val to = targetState.destination.route
    return from in TOP_LEVEL_ROUTES && to in TOP_LEVEL_ROUTES
}

/**
 * Root composable that manages navigation state and the floating bottom nav pill.
 * Uses a Box overlay so the pill floats over content.
 */
@Composable
fun NostrVaultNavHost(
    isSetupComplete: Boolean,
    modifier: Modifier = Modifier,
    configStore: ConfigStore,
    feedService: FeedService,
    nostrService: NostrService,
    logStore: LogStore,
    dmUnreadCount: StateFlow<Int>,
    /** Any joined group with unread messages (GroupUnread): the Messages dot lights for it too. */
    groupsUnread: StateFlow<Boolean>,
    /** Any joined group's voice room is live (GroupLive): "Live" on the Messages tab. */
    groupsLive: StateFlow<Boolean> = kotlinx.coroutines.flow.MutableStateFlow(false),
    hasNewRelayActivity: StateFlow<Boolean>,
    accountUnread: StateFlow<com.nostrvault.data.model.AccountUnread>,
) {
    val navController = rememberNavController()
    val scope = rememberCoroutineScope()
    val context = androidx.compose.ui.platform.LocalContext.current
    val backStackEntry by navController.currentBackStackEntryAsState()
    val currentRoute = backStackEntry?.destination?.route
    val backStack by navController.currentBackStack.collectAsState()
    val selectedTab = selectedTabRoute(backStack.map { it.destination.route })

    // The trust globe and the relay river, its other side, stay dark in every mode, so the app draws
    // dark while one is on top (AppPalette.overGlobe). Written here, during composition, so
    // the theme flips in the same frame the globe appears.
    val onGlobe = currentRoute == Screen.WOT.route
    if (AppPalette.overGlobe != onGlobe) AppPalette.overGlobe = onGlobe
    DisposableEffect(Unit) { onDispose { AppPalette.overGlobe = false } }

    // In picture-in-picture the window shows the video only (PiP plan lane C).
    val isInPiP by com.nostrvault.ui.components.VideoPiPBridge.isInPiP.collectAsState()
    val showBottomBar = showsBottomBar(currentRoute) && !isInPiP

    // Fixed at first composition, never the live flag (see setupStartRoute).
    val startDestination = remember { setupStartRoute(isSetupComplete) }
    // So a config reset mid-run opens the wizard itself.
    var setupWasComplete by remember { mutableStateOf(isSetupComplete) }
    LaunchedEffect(isSetupComplete) {
        openSetupWizardIfReset(navController, setupWasComplete, isSetupComplete)
        setupWasComplete = isSetupComplete
    }

    // Account switcher state
    var showAccountSwitcher by remember { mutableStateOf(false) }
    val configState = configStore.config.collectAsState()
    val config by configState
    val activeHexState = configStore.activeAccountHexPubkey.collectAsState()
    val activeHex by activeHexState
    // Not read here directly: every profile batch (an alert's author, a feed
    // row's) would redraw this host and the bar. Only the roster and the
    // active account's picture and name are read, and they change far less.
    val profilesState = nostrService.profiles.collectAsState()
    val unreadState = accountUnread.collectAsState()
    val navAccounts by remember {
        derivedStateOf { navBarAccounts(configState.value, profilesState.value, unreadState.value, activeHexState.value) }
    }
    val isOwner = config.activeAccountNpub.isNullOrBlank()
    // An added account's own relay lists (kind 10002 / 10050) into its own copy on switching to it and at launch
    // (#3939): it never reads the owner's. Both calls also re-check the owner's; neither publishes.
    LaunchedEffect(activeHex, isOwner) {
        if (!isOwner && activeHex.isNotEmpty()) {
            runCatching { nostrService.adoptPublishedRelayList() }
            runCatching { nostrService.adoptPublishedDMRelayList() }
        }
    }
    val unreadDMs by dmUnreadCount.collectAsState()
    val unreadGroups by groupsUnread.collectAsState()
    val liveGroups by groupsLive.collectAsState()
    val relayActivity by hasNewRelayActivity.collectAsState()
    val vaultZapsOnly = config.zapsOnlyMode
    val switchAccounts = navAccounts.accounts
    // From the account sheet or the account picture's hold menu.
    fun selectAccount(npub: String) {
        // The Profile tab follows the switch on its own. A pushed profile is
        // pinned to a pubkey nav arg, so if it is our OWN, re-navigate it to
        // the newly active account. Leave it untouched when viewing someone
        // else's profile.
        val previousHex = activeHex
        val viewingOwnProfile = currentRoute == Screen.Profile.route &&
            backStackEntry?.arguments?.getString("pubkey") == previousHex
        val newHex = switchAccounts.firstOrNull { it.npub == npub }?.hexPubkey
        scope.launch {
            configStore.switchActiveAccount(npub)
            if (viewingOwnProfile && newHex != null) {
                navController.navigate(Screen.Profile.createRoute(newHex)) {
                    popUpTo(Screen.Profile.route) { inclusive = true }
                    launchSingleTop = true
                }
            }
        }
    }
    // The account picture's hold menu: an account, one of its three settings rows, or the Mesh browser.
    fun pickFromAccountMenu(id: String) {
        when (id) {
            AccountTabPicker.APP_SETTINGS -> navController.navigate(Screen.Settings.route) { launchSingleTop = true }
            AccountTabPicker.MESH_SETTINGS -> navController.navigate(Screen.Devices.route) { launchSingleTop = true }
            AccountTabPicker.RELAY_SETTINGS -> navController.navigate(Screen.Relays.route) { launchSingleTop = true }
            AccountTabPicker.MESH_BROWSER -> com.nostrvault.ui.screens.browser.InAppBrowser.openMeshBrowser(context)
            else -> selectAccount(id)
        }
    }
    // Messages and WoT hold menus (iOS #3024): the list or level is parked for
    // the screen, which takes it now or once built; the tab comes up bare.
    fun showTabBare(screen: Screen) {
        if (currentRoute != screen.route) {
            navController.navigate(screen.route) {
                popUpTo(Screen.Feed.route) { saveState = true }
                launchSingleTop = true
                restoreState = true
            }
        }
        navController.popBackStack(screen.route, inclusive = false)
    }
    fun pickFromMessagesMenu(id: String) { if (MessagesDockPicker.open(context, id)) showTabBare(Screen.DMInbox) }
    fun pickFromWotMenu(id: String) { if (WotDockPicker.open(id)) showTabBare(Screen.WOT) }
    // A page picked from the Vault tab's hold menu: the tab applies it (its
    // ViewModel owns the lists), now or as soon as it is built.
    fun openVaultMode(mode: com.nostrvault.data.model.VaultMode) {
        VaultTabPicker.request.value = mode
        if (currentRoute != Screen.Dashboard.route) {
            navController.navigate(Screen.Dashboard.route) {
                popUpTo(Screen.Feed.route) { saveState = true }
                launchSingleTop = true
                restoreState = true
            }
        }
    }
    // Zaps Only hides Likes: a like then lights no Vault list.
    LaunchedEffect(config.zapsOnlyMode) { RelayForegroundService.setZapsOnlyMode(config.zapsOnlyMode) }
    // The Vault tab's dot is per account: the one on screen shows its own.
    LaunchedEffect(activeHex) { RelayForegroundService.switchNewsAccount(activeHex) }

    // A tutorial whose cards are on another page goes there: a last card's
    // "Next", or Replay in Settings. WoT is the WoT tab, Your Vault and Vault
    // in Your Pocket the Vault tab (which opens its dashboard for Vault in
    // Your Pocket, over either half), Wallet Connect the wallet. A page starting its own tutorial is
    // already on it.
    val web = WebSideStore.get(context)
    val activeTutorial by com.nostrvault.tutorials.TutorialCenter.active.collectAsState()
    LaunchedEffect(activeTutorial) {
        val route = activeTutorial?.let(::tutorialRoute) ?: return@LaunchedEffect
        if (route == Screen.WOT.route) web.show(WebSide.TRUST)
        if (route == Screen.Feed.route || navController.currentDestination?.route == route) return@LaunchedEffect
        navigateToTutorialRoute(navController, route)
    }
    // Its cards wait while another tab is up: Feed's, which opens no tab of
    // its own above, drew arrowless on the Vault tab once its anchor left (V-D8).
    val tutorialOffPage = !tutorialShowsOn(activeTutorial, selectedTab, currentRoute) ||
        (activeTutorial == com.nostrvault.tutorials.TutorialID.WOT && web.side != WebSide.TRUST)
    LaunchedEffect(tutorialOffPage) { com.nostrvault.tutorials.TutorialCenter.offPage.value = tutorialOffPage }

    RelayChatsVisitEffect(::showTabBare)
    GroupsFeedVisitEffect(::showTabBare)
    PendingDeepLinkEffect(isSetupComplete, configStore, feedService, navController)
    WotOpenEffect(navController)

    // Quick taps on a tab: the third is a triple-tap (TabTapCounter).
    val tabTaps = remember { TabTapCounter() }
    fun tripleTap(screen: Screen) {
        if (screen == Screen.WOT) {
            web.flip()
            return showTabBare(Screen.WOT)
        }
        // Over a note opened from the tab: back to the tab's own page first.
        navController.popBackStack(screen.route, inclusive = false)
        if (screen == Screen.Feed) {
            // The Following feed, at its top. The feed applies the pick; the
            // scroll request then tops whichever list it lands on.
            if (FeedTabPicker.shownMode != com.nostrvault.data.model.FeedMode.FOLLOWING) FeedTabPicker.request.value = com.nostrvault.data.model.FeedMode.FOLLOWING
            feedService.requestScrollToTop()
        } else {
            // The main Vault page, at its top (VaultTopRequest waits for it).
            VaultTopRequest.pending = true
            openVaultMode(com.nostrvault.data.model.VaultMode.ACTIVITY)
        }
    }

    // The bars fold with the scroll, following the finger, where the iPhone
    // folds them (see [foldsChromeOnScroll]); "disable tab bar animation"
    // keeps them shown.
    val chromeFolds = foldsChromeOnScroll(currentRoute)
    val chromeConnection = rememberScrollChromeConnection(
        enabled = chromeFolds && !config.disableTabBarAnimation,
    )

    // An artist or album opened from the full player off the Feed tab: go
    // back to the Feed tab, which switches to Music and shows the page.
    val musicReveal by com.nostrvault.ui.screens.music.MusicFeedState.revealRequested.collectAsState()
    LaunchedEffect(musicReveal) {
        if (musicReveal && currentRoute != Screen.Feed.route) {
            navController.popBackStack(Screen.Feed.route, inclusive = false)
        }
    }

    // A boost note's Play row off the Feed tab: back to the Feed tab, which shows Audio › Podcasts.
    val podcastReveal by com.nostrvault.ui.screens.podcasts.PodcastsTabState.revealRequested.collectAsState()
    LaunchedEffect(podcastReveal) {
        if (podcastReveal && currentRoute != Screen.Feed.route) {
            navController.popBackStack(Screen.Feed.route, inclusive = false)
        }
    }

    // A tapped #hashtag anywhere under the nav host opens that hashtag's feed
    // (iOS `.hashtagLinks()`). The same tag already on top is left alone.
    val openHashtag: (String) -> Unit = remember(navController) {
        { raw ->
            HashtagLink.normalize(raw)?.let { tag ->
                val top = navController.currentBackStackEntry
                val onTop = top?.destination?.route == Screen.HashtagFeed.route &&
                    top.arguments?.getString("tag") == tag
                if (!onTop) navController.navigate(Screen.HashtagFeed.createRoute(tag))
            }
        }
    }

    Box(modifier = modifier.fillMaxSize()) {
        CompositionLocalProvider(LocalOpenHashtag provides openHashtag) {
            NavHost(
                navController = navController,
                startDestination = startDestination,
                modifier = Modifier.fillMaxSize().nestedScroll(chromeConnection),
                // Motion matched to the navigation type: lateral tab switches use a
                // Material "fade-through" (fade + subtle scale), hierarchical pushes use
                // "shared-axis Z" (zoom into/out of depth). See navMotion() below.
                enterTransition = {
                    if (isTabSwitch()) ShellMotion.growIn(tabMotion(), from = ShellMotion.TAB_FROM)
                    else ShellMotion.growIn(pushMotion(), from = 0.80f)
                },
                exitTransition = {
                    if (isTabSwitch()) fadeOut(tabMotion())
                    else ShellMotion.growOut(pushMotion(), to = 1.10f)
                },
                popEnterTransition = {
                    if (isTabSwitch()) ShellMotion.growIn(tabMotion(), from = ShellMotion.TAB_FROM)
                    else ShellMotion.growIn(pushMotion(), from = 1.10f)
                },
                popExitTransition = {
                    if (isTabSwitch()) fadeOut(tabMotion())
                    else ShellMotion.growOut(pushMotion(), to = 0.80f)
                },
            ) {
                tabRoutes(navController, activeHexState)
                detailRoutes(navController, feedService)
                groupRoutes(navController)
                walletRoutes(navController)
                settingsRoutes(navController, nostrService)
                vaultRoutes(navController, logStore, feedService)
                mediaRoutes(navController)
                sharePortalRoutes(navController)
            }
        }

        // Shared by the mini player and the folded bar's now-playing disc.
        val musicActions = remember(navController) {
            com.nostrvault.ui.screens.music.MusicActions(
                onShare = { navController.navigate(Screen.ComposeNote.createRoute(text = it)) },
                onOpenProfile = { navController.navigate(Screen.Profile.createRoute(it)) },
                npubToHex = nostrService::npubToHex,
            )
        }

        // The voice room kept going in the background opens again over the tab.
        val openVoiceRoom: (com.nostrvault.data.model.groups.GroupRef) -> Unit = remember(navController) {
            { ref -> navController.navigate(Screen.GroupVoiceRoom.createRoute(ref)) { launchSingleTop = true } }
        }

        // Floating bottom nav pill overlay
        if (showBottomBar) {
            // The bar reads the fold progress in layout and draw only, so a drag
            // never recomposes it or the tab content under it.
            val condenseTab = chromeFolds

            // Contextual condensed action (icon + tint + click), matching iOS:
            // compose, or on the Vault tab (either half) the Vault Dashboard,
            // in the accent (the dashboard shows relay health, not the button).
            val colors = LocalNostrVaultColors.current
            val opensVaultDashboard = currentRoute == Screen.Dashboard.route
            val condensedActionIcon = if (opensVaultDashboard) NostrVaultIcons.TabVault else NostrVaultIcons.Compose
            val condensedActionTint = colors.primary
            // A read-only sign-in can't sign a post: no compose action.
            val canSign = com.nostrvault.ui.components.rememberCanSign()
            val onCondensedAction: (() -> Unit)? = if (opensVaultDashboard) {
                { feedService.requestRelayDashboard() }
            } else {
                // On the Feed tab, what its Post button does: in Groups and Relays only to the relays there.
                com.nostrvault.ui.screens.feed.FeedPencil.action(currentRoute, canSign, com.nostrvault.ui.screens.feed.FeedPencil.post) {
                    navController.navigate(Screen.ComposeNote.createRoute())
                }
            }

            val density = LocalDensity.current
            DisposableEffect(Unit) {
                onDispose { FloatingNavBarInset.height.value = 0.dp }
            }
            Box(
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .onSizeChanged { size ->
                        FloatingNavBarInset.height.value = with(density) { size.height.toDp() }
                    },
            ) {
                BottomNavBar(
                    currentRoute = selectedTab,
                    activeAccountPubkey = activeHex,
                    activeAvatarUrl = navAccounts.avatarUrl,
                    activeDisplayName = navAccounts.displayName,
                    isOwner = isOwner,
                    foldProgress = { if (condenseTab) ScrollChrome.progress else 0f },
                    // DM or group unread; Requests stay out (Logen 283d8461).
                    hasUnreadDMs = MessagesDot.lit(unreadDMs, unreadGroups),
                    messagesLive = liveGroups,
                    hasNewRelayActivity = relayActivity,
                    onNavigate = { screen ->
                        tabTaps.tap(screen, android.os.SystemClock.uptimeMillis())
                        // The dot goes to where the news is, not to the list
                        // you left. The list clears once it is on screen.
                        if (screen == Screen.Dashboard && relayActivity) {
                            VaultSection.requestOpenNewActivity()
                        }
                        val route = if (screen == Screen.Profile) {
                            PROFILE_TAB_ROUTE
                        } else {
                            screen.route
                        }
                        navController.navigate(route) {
                            popUpTo(Screen.Feed.route) { saveState = true }
                            launchSingleTop = true
                            restoreState = true
                        }
                    },
                    onReselect = { screen ->
                        val triple = tabTaps.tap(screen, android.os.SystemClock.uptimeMillis())
                        if (triple && TabTapCounter.takes(screen)) {
                            tripleTap(screen)
                            return@BottomNavBar
                        }
                        // Over a note opened from the Feed or the Vault: back
                        // to the tab (iOS clears its path). The next tap goes
                        // to the top, so a double tap is back and up. Read
                        // live, so a fast second tap sees the first one's pop.
                        val stack = navController.currentBackStack.value.map { it.destination.route }
                        if (tabTapGoesBack(screen.route, stack)) {
                            navController.popBackStack(screen.route, inclusive = false)
                            return@BottomNavBar
                        }
                        when (screen) {
                            Screen.Feed -> feedService.requestScrollToTop()
                            // The Vault tab's half on screen scrolls to the top;
                            // the WOT globe goes back to you, the river to all of it; the Profile tab
                            // scrolls to the top.
                            Screen.Dashboard, Screen.WOT, Screen.Profile -> {
                                TabReselect.request(screen)
                            }
                            // Out of a relay's chats, a search or Requests: Messages itself, at its top.
                            Screen.DMInbox -> MessagesDockPicker.request.value = MessagesDockMenu.Pick.Messages
                            else -> {
                                // Other tabs: pop back to root if deep, otherwise no-op for now
                                navController.popBackStack(screen.route, inclusive = false)
                            }
                        }
                    },
                    // As iOS: holding the avatar does nothing with one account.
                    onAccountSwitcher = {
                        if (switchAccounts.size > 1) {
                            showAccountSwitcher = true
                        }
                    },
                    condensedActionIcon = condensedActionIcon,
                    condensedActionLabel = if (opensVaultDashboard) "Vault Dashboard" else "Compose new post",
                    condensedActionTint = condensedActionTint,
                    onCondensedAction = onCondensedAction,
                    onExpand = { ScrollChrome.expand(scope) },
                    nowPlaying = {
                        // In a group voice room: its microphone, left of the now-playing disc.
                        com.nostrvault.ui.screens.groups.CollapsedVoiceRoomButton(onOpenRoom = openVoiceRoom)
                        com.nostrvault.ui.screens.music.CollapsedNowPlayingButton(musicActions)
                    },
                    onPickVaultMode = { mode -> openVaultMode(mode) },
                    onPickMessages = { id -> pickFromMessagesMenu(id) },
                    onPickWot = { id -> pickFromWotMenu(id) },
                    // As iOS: the hold menu has the settings rows, so it opens with one account too.
                    onPickAccount = { id -> pickFromAccountMenu(id) },
                    onPickFeedMode = { pick ->
                        // The feed applies it (its ViewModel owns the mode),
                        // now or as soon as it is back on screen.
                        FeedTabPicker.send(pick)
                        if (currentRoute != Screen.Feed.route) {
                            navController.navigate(Screen.Feed.route) {
                                popUpTo(Screen.Feed.route) { saveState = true }
                                launchSingleTop = true
                                restoreState = true
                            }
                        }
                    },
                )
            }
        }

        // Music mini player: above the bottom bar on every tab while a song or
        // a live stream is loaded. On tabs with a floating button (Post,
        // Blossom, Relay) it stops short of it so the two share the row.
        // Folds away with the bar and the floating button; the folded bar
        // carries a small now-playing disc instead (iOS ChromeFold). The fold
        // is read in FoldBlocked, so its flip never recomposes this host.
        if (showsMiniPlayer(currentRoute) && !isInPiP) FoldBlocked(
            whenFolded = true,
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .padding(
                    bottom = FloatingButtonRow.rowBottom,
                    // Stops short of the screen's floating button, which
                    // sits level with it (FloatingButtonRow); the bar's own
                    // 12dp side inset already counts toward the gap.
                    end = (FloatingButtonRow.reservedWidth - 12.dp).coerceAtLeast(0.dp),
                )
                .chromeFold(),
        ) { com.nostrvault.ui.screens.music.MiniPlayerBar(actions = musicActions) }

        // In a group voice room: the "in a room" bar in the same row, above
        // the mini player when music is loaded too. Folds with it; the folded
        // bar carries the microphone disc instead (CollapsedVoiceRoomButton).
        if (showsMiniPlayer(currentRoute) && !isInPiP) FoldBlocked(
            whenFolded = true,
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .padding(
                    bottom = FloatingButtonRow.rowBottom,
                    end = (FloatingButtonRow.reservedWidth - 12.dp).coerceAtLeast(0.dp),
                )
                .chromeFold(),
        ) { com.nostrvault.ui.screens.groups.GroupVoiceInRoomBar(onOpenRoom = openVoiceRoom) }

        // The live player, over everything above (tab bar and mini player
        // included) rather than on a nav route: it needs the LiveStream object
        // it was opened with, and a route argument would mean re-resolving a
        // replaceable event that may already be gone.
        com.nostrvault.ui.components.LiveStreamHost()
        // A minimized video clip, opened again from the mini player.
        com.nostrvault.ui.components.SharedVideoHost()

        // Hold-the-account-picture list: over everything, the bar included.
        if (showBottomBar) {
            AccountTabPickerOverlay(accounts = switchAccounts, onPick = { id -> pickFromAccountMenu(id) })
        }
        // Hold-the-Vault-tab pages: over everything, the bar included.
        if (showBottomBar) {
            VaultTabPickerOverlay(
                zapsOnly = vaultZapsOnly,
                onPick = { mode -> openVaultMode(mode) },
            )
        }
        // Hold-Messages lists and hold-WoT levels: over everything, the bar included.
        if (showBottomBar) {
            MessagesDockPickerOverlay(
                directUnread = unreadDMs > 0,
                onMessagesTab = selectedTab == Screen.DMInbox.route,
                onPick = { id -> pickFromMessagesMenu(id) },
            )
            WotDockPickerOverlay(onGlobe = selectedTab == Screen.WOT.route && web.side == WebSide.TRUST, onPick = { id -> pickFromWotMenu(id) })
        }
        // Hold-the-Feed-tab list: over everything, the bar included.
        if (showBottomBar) {
            FeedTabPickerOverlay(
                onPick = { pick ->
                    FeedTabPicker.send(pick)
                    if (currentRoute != Screen.Feed.route) {
                        navController.navigate(Screen.Feed.route) {
                            popUpTo(Screen.Feed.route) { saveState = true }
                            launchSingleTop = true
                            restoreState = true
                        }
                    }
                },
            )
        }

        // Zap flights cross the whole window, so they're drawn above it all.
        if (!isInPiP) ZapFlightStage()
    }

    // Account switcher bottom sheet
    if (showAccountSwitcher) {
        AccountSwitcherSheet(
            accounts = switchAccounts,
            onSelectAccount = { npub -> selectAccount(npub) },
            onDismiss = { showAccountSwitcher = false },
        )
    }
}

/** The page a tutorial's cards are on. Your Vault's are on the Vault tab's relay half;
 *  WoT's on the WoT tab's globe (iOS 993f42e1: replay and "Next" open it). */
internal fun tutorialRoute(id: com.nostrvault.tutorials.TutorialID): String = when (id) {
    com.nostrvault.tutorials.TutorialID.WOT -> Screen.WOT.route
    com.nostrvault.tutorials.TutorialID.VAULT,
    com.nostrvault.tutorials.TutorialID.POCKET_RELAY -> Screen.Dashboard.route
    com.nostrvault.tutorials.TutorialID.WALLET_CONNECT -> Screen.Wallet.route
    // Listed, not `else`: a new tutorial must pick its tab or this fails to
    // compile. WOT once fell through to Feed and drew its cards arrowless.
    com.nostrvault.tutorials.TutorialID.FILL_YOUR_VAULT,
    com.nostrvault.tutorials.TutorialID.FEEDS,
    com.nostrvault.tutorials.TutorialID.IMPORT_TOUR -> Screen.Feed.route
}

/** Whether [id]'s cards may show while [selectedTab] is lit (V-D8): never on
 *  another tab. Off the tabs (setup) they show as before. The wallet isn't a
 *  tab: it opens over whichever one was up, which stays lit, so its cards go
 *  by the page itself. Going by the tab hid them on their own page. */
internal fun tutorialShowsOn(id: com.nostrvault.tutorials.TutorialID?, selectedTab: String?, page: String?): Boolean {
    if (id == null) return true
    val route = tutorialRoute(id)
    if (route !in TOP_LEVEL_ROUTES) return page == route
    return selectedTab !in TOP_LEVEL_ROUTES || route == selectedTab
}

/** Tabs open as the bottom bar opens them, then drop anything their saved
 *  stack brings back (a thread, or the wallet an earlier card opened), so
 *  the tab itself is on screen for its cards. The wallet goes on top. */
internal fun navigateToTutorialRoute(navController: androidx.navigation.NavHostController, route: String) {
    if (route == Screen.Wallet.route) {
        navController.navigate(route) { launchSingleTop = true }
        return
    }
    navController.navigate(route) {
        popUpTo(Screen.Feed.route) { saveState = true }
        launchSingleTop = true
        restoreState = true
    }
    navController.popBackStack(route, inclusive = false)
}

/**
 * Screens whose scrolling folds the bottom bar, as on iPhone
 * (`scrollDirectionTracking`): Feed, both halves of Vault (Media included),
 * a profile (yours or pushed) and the article reader. The WoT globe
 * and the rest keep the bar shown.
 */
internal fun foldsChromeOnScroll(route: String?): Boolean = route in FOLDING_ROUTES

private val FOLDING_ROUTES = setOf(
    Screen.Feed.route,
    Screen.Dashboard.route,
    PROFILE_TAB_ROUTE,
    Screen.Profile.route,
    Screen.ArticleReader.route,
)
