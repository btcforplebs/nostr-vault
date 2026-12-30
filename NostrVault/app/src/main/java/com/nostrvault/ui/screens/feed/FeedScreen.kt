package com.nostrvault.ui.screens.feed

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.unit.dp
import androidx.compose.ui.zIndex
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.coroutines.launch
import com.nostrvault.data.model.FeedLayoutMode
import com.nostrvault.data.model.FeedMode
import com.nostrvault.data.model.groups.GroupsFeedPost
import com.nostrvault.data.model.ReelsScope
import com.nostrvault.ui.components.ThreadLineAnchor
import com.nostrvault.ui.components.GlassScaffold
import com.nostrvault.ui.components.ScrollCondenseEffect
import com.nostrvault.ui.components.newPostsFold
import com.nostrvault.ui.components.FoldBlocked
import com.nostrvault.ui.components.SkeletonFeed
import com.nostrvault.ui.components.rememberFilterNoteState
import com.nostrvault.ui.theme.*
import com.nostrvault.service.FeedLanguage
import com.nostrvault.service.LocalDvmFeeds
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner

/**
 * Main feed screen with mode tabs, pull-to-refresh, and infinite scroll.
 * Port of FeedView.swift.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun FeedScreen(
    onNoteClick: (String) -> Unit,
    onArticleClick: (String) -> Unit,
    onProfileClick: (String) -> Unit,
    /** Opens a DM with a pubkey, its box prefilled (Message seller). */
    onMessageUser: (pubkey: String, draft: String) -> Unit = { _, _ -> },
    onCompose: () -> Unit,
    /** Opens the diVine, article or recipe composer. */
    onComposeMode: (com.nostrvault.ui.screens.ModeComposerKind) -> Unit = {},
    /** Opens the composer with [text] filled in (Share a song to Nostr). */
    onComposeText: (String) -> Unit = {},
    onReply: ((String) -> Unit)? = null,
    onQuote: ((String) -> Unit)? = null,
    /** Opens the note composer bound to the Relays feed's picked relays (plan §2e). */
    onComposeRelays: (List<String>) -> Unit = { onCompose() },
    /** Opens a group screen from the Groups feed: a voice room, a relay's page, joining. */
    onOpenGroups: (route: String) -> Unit = {},
    /** Opens the feed dashboard (feed menu > Dashboard). */
    onOpenDashboard: () -> Unit = {},
    viewModel: FeedViewModel = hiltViewModel(),
    hashtagsViewModel: HashtagsFeedViewModel = hiltViewModel(),
    relaysViewModel: com.nostrvault.ui.screens.feed.relays.RelaysFeedViewModel = hiltViewModel(),
    groupsViewModel: com.nostrvault.ui.screens.feed.groups.GroupsFeedViewModel = hiltViewModel(),
    byPersonViewModel: com.nostrvault.ui.screens.feed.byperson.ByPersonViewModel = hiltViewModel(),
) {
    val feedMode by viewModel.feedMode.collectAsState()
    // Fill your feed: while its meter is up, a tapped person opens the small
    // profile card (look before you follow), Post rises above the open meter
    // and the feed's end scrolls clear of it.
    val guidePhase by com.nostrvault.vaultguide.FillYourVaultCoordinator.phase.collectAsState()
    val guideMeterOn by com.nostrvault.vaultguide.FillYourVaultCoordinator.meterOn.collectAsState()
    val guideCollapsed by com.nostrvault.vaultguide.FillYourVaultCoordinator.meterCollapsed.collectAsState()
    val guideMeterHeight by com.nostrvault.vaultguide.FillYourVaultCoordinator.meterHeight.collectAsState()
    val guideMeterShowing = com.nostrvault.vaultguide.FillYourFeedGuide.showsMeter(guidePhase, guideMeterOn)
    val meterLift = if (guideMeterShowing && !guideCollapsed && guideMeterHeight > 0.dp) guideMeterHeight + 10.dp else 0.dp
    // The lists' end also clears the voice room bar while it shows (Post stays put: the bar stops short of it).
    val listLift = meterLift + com.nostrvault.ui.navigation.VoiceBarInset.animatedHeight()
    val openProfile: (String) -> Unit = { pubkey ->
        if (com.nostrvault.vaultguide.FillYourFeedGuide.opensProfileCard(guideMeterShowing)) {
            com.nostrvault.vaultguide.FillYourVaultCoordinator.profileCardPubkey.value = pubkey
        } else {
            onProfileClick(pubkey)
        }
    }
    // The Feeds tutorial starts here the first time the feed shows (after
    // Fill your vault; see TutorialProgress). Its cards point at the picker.
    // Re-checked when a status is saved, so an account whose Fill your vault
    // is marked done after its follow list loads gets Feeds in this launch.
    val activeHex by viewModel.activeHexPubkey.collectAsState()
    val tutorialRevision by com.nostrvault.tutorials.TutorialCenter.revision.collectAsState()
    // Fresh from the guide, it waits for Discover's first posts (FirstPostsGate).
    val waitingForPosts by com.nostrvault.vaultguide.FirstPostsGate.waiting.collectAsState()
    LaunchedEffect(activeHex, tutorialRevision, waitingForPosts) {
        if (waitingForPosts) return@LaunchedEffect
        com.nostrvault.tutorials.TutorialCenter.startIfEligible(com.nostrvault.tutorials.TutorialID.FEEDS, activeHex)
    }
    // Hashtags keeps its own list: its rows are not the note list's.
    val hashtagsListState = rememberLazyListState()
    // The post button writes what the feed shows: a diVine in diVines, an
    // article in Articles, a recipe in Recipes, a note everywhere else.
    val modeComposer = when (feedMode) {
        FeedMode.REELS -> com.nostrvault.ui.screens.ModeComposerKind.DIVINE
        FeedMode.ARTICLES -> com.nostrvault.ui.screens.ModeComposerKind.ARTICLE
        FeedMode.RECIPES -> com.nostrvault.ui.screens.ModeComposerKind.RECIPE
        FeedMode.MARKETPLACE -> com.nostrvault.ui.screens.ModeComposerKind.LISTING
        FeedMode.POLLS -> com.nostrvault.ui.screens.ModeComposerKind.POLL
        else -> null
    }
    // In Relays, a post goes only to the relays picked when Post was tapped.
    val postAction: () -> Unit = {
        // Nothing picked: pick first. An empty set made the route drop `relays`, so the post went everywhere (Apple: never).
        if (feedMode == FeedMode.RELAYS) relaysViewModel.selected.value.let { if (it.isEmpty()) relaysViewModel.openPicker() else onComposeRelays(it) }
        // In Groups, only to the relay on screen; on Never Connect, nowhere.
        else if (feedMode == FeedMode.GROUPS) when (val to = groupsViewModel.postsTo()) {
            is GroupsFeedPost.Only -> onComposeRelays(listOf(to.relay))
            GroupsFeedPost.Nowhere -> Unit
            GroupsFeedPost.AsUsual -> onCompose()
        }
        else modeComposer?.let(onComposeMode) ?: onCompose()
    }
    // Only whether there is a relay: the page itself is read by the bar and the feed.
    val hasGroupRelay by remember(groupsViewModel) { groupsViewModel.page.map { it.relay != null }.distinctUntilChanged() }
        .collectAsState(groupsViewModel.page.value.relay != null)
    val groupsPost by groupsViewModel.post.collectAsState(groupsViewModel.postsTo())
    val relaysListState = rememberLazyListState()
    /** Song or Episode picked from the Post fan, while it opens (PostFanAudio.kt). */
    var audioPick by remember { mutableStateOf<PostFanType?>(null) }
    val canSign = com.nostrvault.ui.components.rememberCanSign()
    val liveStreams by viewModel.liveStreams.collectAsState()
    val liveLoading by viewModel.liveLoading.collectAsState()
    val marketListings by viewModel.marketListings.collectAsState()
    val marketLoading by viewModel.marketLoading.collectAsState()
    val marketCategory by viewModel.marketCategory.collectAsState()
    val marketScope by viewModel.marketScope.collectAsState()
    val marketFollowSetIsEmpty by viewModel.marketFollowSetIsEmpty.collectAsState()
    val marketGlobalWarning by viewModel.marketGlobalWarning.collectAsState()
    val notes by viewModel.filteredNotes.collectAsState()
    LaunchedEffect(waitingForPosts, feedMode, notes) {
        if (waitingForPosts && com.nostrvault.vaultguide.FirstPostsGate.postsShown(
                feedMode == FeedMode.DISCOVERY, notes.map { it.id })
        ) com.nostrvault.vaultguide.FillYourVaultCoordinator.startFeedsTutorial()
    }
    val mediaNotes by viewModel.mediaNotes.collectAsState()
    val isRefreshing by viewModel.isRefreshing.collectAsState()
    val isRelayImporting by viewModel.isRelayImporting.collectAsState()
    val relayImportStatus by viewModel.relayImportStatus.collectAsState()
    val isLoadingMore by viewModel.isLoadingMore.collectAsState()
    val connectionStatus by viewModel.connectionStatus.collectAsState()
    val isLoadingExtendedNetwork by viewModel.isLoadingExtendedNetwork.collectAsState()
    val extendedNetworkFound by viewModel.extendedNetworkFound.collectAsState()
    val isLoadingPopular by viewModel.isLoadingPopular.collectAsState()
    val isLoadingFeed by viewModel.isLoadingFeed.collectAsState()
    val isLoadingContacts by viewModel.isLoadingContacts.collectAsState()
    val hasAttemptedContactLoad by viewModel.hasAttemptedContactLoad.collectAsState()
    val hasAnyNotes by viewModel.hasNotes.collectAsState()
    val isRelayBooting by viewModel.isRelayBooting.collectAsState()
    val relayBootStatus by viewModel.relayBootStatus.collectAsState()
    val feedRelaysUnreachable by viewModel.feedRelaysUnreachable.collectAsState()
    val liveLoadFailed by viewModel.liveLoadFailed.collectAsState()
    val liveFollowSetIsEmpty by viewModel.liveFollowSetIsEmpty.collectAsState()
    val liveGlobalGate by viewModel.liveGlobalGate.collectAsState()
    val marketLoadFailed by viewModel.marketLoadFailed.collectAsState()
    val followedPubkeys by viewModel.followedPubkeys.collectAsState()
    // Read by the list rows (FeedNoteList), not here: passed as State so only they recompose.
    val unavailableNoteIdsState = viewModel.unavailableNoteIds.collectAsState()
    // Read straight off the ViewModel's snapshot map. Collecting it here would
    // subscribe the whole screen to every metadata batch; each feed row narrows
    // its own read below instead.
    val allProfiles = viewModel.profileState
    val layoutMode by viewModel.layoutMode.collectAsState()
    val isThreaded by viewModel.threadedModeEnabled.collectAsState()
    val feedThreadsState = viewModel.feedThreads.collectAsState()
    val feedThreads by feedThreadsState
    val autoLoad by viewModel.autoLoadEnabled.collectAsState()
    val showNewPostsPill by viewModel.showNewPostsPill.collectAsState()
    val showReposts by viewModel.showReposts.collectAsState()
    val showReplies by viewModel.showReplies.collectAsState()
    val mediaFollowingOnly by viewModel.mediaFollowingOnly.collectAsState()
    val articlesScope by viewModel.articlesScope.collectAsState()
    val recipesScope by viewModel.recipesScope.collectAsState()
    val pollsScope by viewModel.pollsScope.collectAsState()
    val pollStatus by viewModel.pollStatus.collectAsState()
    val liveScope by viewModel.liveScope.collectAsState()
    val popularFilter by viewModel.popularFilter.collectAsState()
    val globalShowsEveryone by viewModel.globalShowsEveryone.collectAsState()
    val globalFeedLanguages by viewModel.globalFeedLanguages.collectAsState()
    val trustGraphReady by viewModel.trustGraphReady.collectAsState()
    val noWebOfTrustYet by viewModel.noWebOfTrustYet.collectAsState()
    val showEngagementStats by viewModel.showEngagementStats.collectAsState()
    val pendingPosts by viewModel.pendingPosts.collectAsState()
    // What a tap on the pill adds here; Auto-load goes by what is waiting.
    val pendingCount = pendingPosts.adds
    // The parent, quote and repost caches are not collected here. Every parent
    // or quote that resolves replaces those maps, and a read at this level
    // re-ran this whole screen and handed every visible row a new map to
    // compare — dozens of times while a page of replies streams in. Each row
    // subscribes to just its own entries in FeedFullNoteRow instead.
    val listState = rememberLazyListState()
    val clipboard = LocalClipboardManager.current
    val scope = rememberCoroutineScope()
    // The pill the layout button leaves: "Layout · Threaded, replies shown" (iOS toolbar note).
    val layoutNote = rememberFilterNoteState()

    // The line open in place in Threaded View (iOS parity: a tap opens inline first).
    // The cards share this one field rather than keeping their own, so it survives
    // a card being recycled off-screen and back by a LazyColumn (per-card `remember` would not).
    val expandedNote = remember { mutableStateOf<String?>(null) }
    var expandedNoteId by expandedNote
    // Holds a tapped thread line where it was when the open line above closes.
    val threadLineAnchor = remember(listState) { ThreadLineAnchor(scope, listState) }

    // Per-thread "show more replies" fold, hoisted for the same reason: a
    // LazyColumn item's own `remember` is dropped when it scrolls out of view.
    val threadFolds = remember { mutableStateMapOf<String, Boolean>() }

    // An artist or album opened from the full player on another feed:
    // the Music feed comes up with the page open.
    val musicReveal by com.nostrvault.ui.screens.music.MusicFeedState.revealRequested.collectAsState()
    LaunchedEffect(musicReveal) {
        if (!musicReveal) return@LaunchedEffect
        com.nostrvault.ui.screens.music.MusicFeedState.consumeReveal()
        if (feedMode != FeedMode.MUSIC) viewModel.setFeedMode(FeedMode.MUSIC)
        com.nostrvault.ui.screens.audio.AudioTabState.select(com.nostrvault.ui.screens.audio.AudioTab.MUSIC)
    }

    // A boost note's Play row: the Audio feed comes up on Podcasts with the show open.
    val podcastReveal by com.nostrvault.ui.screens.podcasts.PodcastsTabState.revealRequested.collectAsState()
    LaunchedEffect(podcastReveal) {
        if (!podcastReveal) return@LaunchedEffect
        com.nostrvault.ui.screens.podcasts.PodcastsTabState.consumeReveal()
        if (feedMode != FeedMode.MUSIC) viewModel.setFeedMode(FeedMode.MUSIC)
        com.nostrvault.ui.screens.audio.AudioTabState.select(com.nostrvault.ui.screens.audio.AudioTab.PODCASTS)
    }

    // Reset expanded note when feed mode or layout mode changes
    LaunchedEffect(feedMode, isThreaded) {
        expandedNoteId = null
    }

    FeedMissingNotesEffects(notes, viewModel)

    // The sheets and dialogs a row or the toolbar opens (FeedScreenSheets.kt).
    val sheets = remember { FeedSheetState() }
    // Threaded lines open the same avatar menu as a full note.
    val feedAvatarMenu = rememberFeedAvatarMenu(viewModel)
    var openListing by sheets::openListing
    var showFeedMenuEditor by sheets::showFeedMenuEditor
    // Reels' Global scope is unmoderated video from the whole network; it sits
    // behind a warning (iOS parity: the same one Media's Global uses there).
    // Global's Everyone scope sits behind the same warning (iOS parity).
    var showGlobalEveryoneWarning by sheets::showGlobalEveryoneWarning
    val reelsScope by viewModel.reelsScope.collectAsState()
    val reelsClassic by viewModel.reelsClassic.collectAsState()

    // Trigger load-more when near bottom
    val shouldLoadMore by remember {
        derivedStateOf {
            val lastVisible = listState.layoutInfo.visibleItemsInfo.lastOrNull()?.index ?: 0
            lastVisible >= listState.layoutInfo.totalItemsCount - 5
        }
    }
    LoadMoreEffect(shouldLoadMore, isLoadingMore, notes.size, viewModel::loadMore)

    // Underrated is computed again every 10 minutes while it is on screen and
    // the app is in front, the new list swapped in under the old (iOS
    // FeedService.refreshWhileOnScreen). Leaving the feed or the screen stops it.
    val feedLifecycle = LocalLifecycleOwner.current.lifecycle
    LaunchedEffect(feedMode) {
        if (!LocalDvmFeeds.refreshesWhileOnScreen(feedMode)) return@LaunchedEffect
        while (true) {
            delay(LocalDvmFeeds.QUIET_REFRESH_MS)
            if (feedLifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)) viewModel.refreshLocalDvmFeed()
        }
    }

    // Load the next rows' photos and avatars while these are on screen.
    // Reads the lists through rememberUpdatedState inside the effect, so a
    // new page or a metadata batch does not restart it.
    FeedPrefetchEffect(listState) { row ->
        if (isThreaded) {
            val thread = feedThreads.getOrNull(row) ?: return@FeedPrefetchEffect emptyList()
            prefetchItemsForThread(thread.entries.map { it.note to (it.depth == 0) }, allProfiles)
        } else {
            val note = notes.getOrNull(row) ?: return@FeedPrefetchEffect emptyList()
            prefetchItemsFor(note, allProfiles)
        }
    }

    // Their quotes and parents too, ahead of the rest of the feed's.
    FeedNearScreenNotesEffect(listState, viewModel) { row ->
        if (isThreaded) feedThreads.getOrNull(row)?.entries?.map { it.note }.orEmpty() else listOfNotNull(notes.getOrNull(row))
    }

    // Track whether the user is at the top of the feed
    val isAtTop by remember {
        derivedStateOf {
            listState.firstVisibleItemIndex == 0 && listState.firstVisibleItemScrollOffset < 50
        }
    }

    // Where the list is relative to its top: the chrome always shows near it.
    ScrollCondenseEffect(
        scrollKey = listState,
        firstVisibleItemIndex = { listState.firstVisibleItemIndex },
        firstVisibleItemScrollOffset = { listState.firstVisibleItemScrollOffset },
    )

    FeedScrollTrackingEffects(listState, notes, viewModel)

    // A tapped post stays open after the reader scrolls away from it, so what
    // matters is whether its row is still on screen.
    val currentOpenRowKey by rememberUpdatedState(openRowKey(expandedNoteId, isThreaded, feedThreads))
    val openRowShown by remember {
        derivedStateOf {
            val key = currentOpenRowKey ?: return@derivedStateOf false
            listState.layoutInfo.visibleItemsInfo.any { it.key == key }
        }
    }
    // The room under the list follows its own rule (keepsTapRoom). It is
    // read inside the LazyColumn's item DSL, so it is a plain state that
    // changes only when the answer flips. A derivedStateOf over layoutInfo
    // read there re-ran the DSL on every layout: each run rebuilt every
    // visible row, which laid out again, every frame while a note was open
    // (Feed perf review 2026-11-27 #1).
    var keepsRoom by remember { mutableStateOf(false) }
    val roomRows by rememberUpdatedState(Triple(isThreaded, feedThreads, notes))
    LaunchedEffect(listState) {
        snapshotFlow {
            val key = currentOpenRowKey ?: return@snapshotFlow false
            val info = listState.layoutInfo
            val (threaded, threads, rows) = roomRows
            val index = info.visibleItemsInfo.firstOrNull { it.key == key }?.index
                ?: if (threaded) threads.indexOfFirst { it.rootId == key } else rows.indexOfFirst { it.id == key }
            keepsTapRoom(index, info.visibleItemsInfo.lastOrNull()?.index ?: -1)
        }.collect { keepsRoom = it }
    }

    // Not while a tapped post is on screen: new posts landing on top would
    // push it off the tap line. They apply once it has scrolled away.
    val rowKeys: () -> List<Any> = { if (isThreaded) feedThreads.map { it.rootId } else notes.map { it.id } }
    FeedAutoApplyEffect(
        viewModel,
        listState,
        waitingCount = { pendingPosts.waiting },
        autoLoad = { autoLoad && !FeedStayPut.holdsForOpenPost(openRowShown, isAtTop) },
        isLoading = { isLoadingFeed },
        isAtTop = { isAtTop },
        rowKeys = rowKeys,
    )
    // "N new above": rows that went in above the reader since the newest row
    // they saw at the top. Scrolling up past them counts them down; the top
    // resets it (FeedStayPut.newAbove).
    var seenTop by remember { mutableStateOf<Any?>(null) }
    LaunchedEffect(Unit) {
        snapshotFlow { if (isAtTop) rowKeys().firstOrNull() else null }
            .collect { top -> if (top != null) seenTop = top }
    }
    val newAbove by remember {
        derivedStateOf {
            if (!autoLoad) 0 else FeedStayPut.newAbove(rowKeys(), seenTop, listState.firstVisibleItemIndex)
        }
    }

    FeedRevealEffect(listState, isThreaded = { isThreaded }, feedThreads = { feedThreads }, notes = { notes }, isAtTop = { isAtTop })

    // Keep your place when switching layouts (iOS PR #130). Expanded and
    // condensed rows are keyed by note id, threaded cards by thread root, so
    // the LazyColumn's own key anchoring loses the post on any switch to or
    // from threaded. The switch reads the topmost visible row in the layout
    // being left; once the new layout's rows exist, the row that shows the
    // same note (its thread card, or the note itself) is brought to the top.
    var layoutAnchor by remember { mutableStateOf<Pair<FeedLayoutAnchor, FeedLayoutMode>?>(null) }
    val captureLayoutAnchor: () -> FeedLayoutAnchor? = {
        val rows = listState.layoutInfo.visibleItemsInfo.map { Triple(it.index, it.offset, it.size) }
        FeedLayoutAnchor.topRowIndex(rows)?.let { row ->
            if (isThreaded) feedThreads.getOrNull(row)?.let(FeedLayoutAnchor::thread)
            else notes.getOrNull(row)?.let { FeedLayoutAnchor.note(it.id) }
        }
    }
    LaunchedEffect(layoutAnchor) {
        val (anchor, from) = layoutAnchor ?: return@LaunchedEffect
        // The new rows arrive a frame or two later (and a thread grouping
        // after that); give up quietly if the note has left the feed.
        val row = withTimeoutOrNull(2_000) {
            snapshotFlow {
                when {
                    layoutMode == from -> null
                    isThreaded != (layoutMode == FeedLayoutMode.THREADED) -> null
                    isThreaded -> anchor.indexInThreads(feedThreads)
                    else -> anchor.indexInNotes(notes.map { it.id })
                }
            }.filterNotNull().first()
        }
        if (row != null) listState.requestScrollToItem(row)
        layoutAnchor = null
    }

    FeedTabEffects(feedMode, viewModel, listState, hashtagsListState, hashtagsViewModel, isAtTop = { isAtTop }, 
        onGroupsToTop = { groupsViewModel.toTop.tryEmit(Unit) }, onOpenMoreFeeds = { showFeedMenuEditor = true })

    // Posts are waiting and either auto-load is off or the user has scrolled
    // away from the top. Never with the pill switched off in Appearance.
    // Reels, Live, Marketplace, Music, Hashtags, Relays and Groups are not views of the note list; the
    // note subscription keeps filling `pending` underneath them, so a pill
    // there would offer posts that cannot show (same fix as iPhone #237).
    val scopeGlobal = when (feedMode) {
        FeedMode.MEDIA -> !mediaFollowingOnly
        FeedMode.ARTICLES -> articlesScope == com.nostrvault.data.model.MediaFeedMode.GLOBAL
        FeedMode.RECIPES -> recipesScope == com.nostrvault.data.model.MediaFeedMode.GLOBAL
        FeedMode.POLLS -> pollsScope == com.nostrvault.data.model.MediaFeedMode.GLOBAL
        FeedMode.LIVE -> liveScope == ReelsScope.GLOBAL
        FeedMode.MARKETPLACE -> marketScope == ReelsScope.GLOBAL
        FeedMode.REELS -> reelsScope == ReelsScope.GLOBAL
        else -> false
    }
    // iOS FeedView.rootContentBase: a feed asked of your follow set has nothing
    // to show until that set is known, and "you follow nobody" needs a
    // finished contact load behind it (FollowingFeedState).
    val isFollowSetFeed = feedMode == FeedMode.FOLLOWING ||
        (!scopeGlobal && feedMode in setOf(FeedMode.ARTICLES, FeedMode.POLLS, FeedMode.MEDIA))
    val followPlaceholder = followingFeedPlaceholder(
        followCount = followedPubkeys.size,
        hasAttemptedContactLoad = hasAttemptedContactLoad,
        isLoadingContacts = isLoadingContacts,
        isLoadingFeed = isLoadingFeed,
        hasNotes = hasAnyNotes,
    )
    val noteListMode = feedMode !in setOf(FeedMode.REELS, FeedMode.LIVE, FeedMode.MARKETPLACE, FeedMode.MUSIC, FeedMode.HASHTAGS, FeedMode.RELAYS, FeedMode.GROUPS, FeedMode.BY_PERSON)
    // With Auto-load on, waiting posts go in by themselves wherever the reader
    // is; below the top the pill offers them while a tapped post holds them back.
    val showNewPosts = FeedStayPut.showsNewPostsPill(showNewPostsPill, autoLoad, pendingCount, isAtTop, openRowShown) && noteListMode
    // Otherwise, what went in above the reader: tap to go up to it.
    val showAbove = showNewPostsPill && !showNewPosts && newAbove > 0 && noteListMode
    val goUpToNew: () -> Unit = { scope.launch { listState.animateScrollToItem(0) } }
    val loadNewPosts: () -> Unit = {
        viewModel.applyPendingNotes()
        viewModel.resortThreads()
        // Scroll toward the top right away; if the animation
        // outruns the prepend, the reveal effect snaps the
        // last bit once the new first note composes.
        scope.launch { listState.animateScrollToItem(0) }
    }

    GlassScaffold(
        // Reels draw edge to edge in black; a window-coloured band fading out
        // behind the toolbar would sit over the top of every video.
        containerColor = if (feedMode == FeedMode.REELS) Color.Black else WindowBackground,
        toolbar = {
            FeedTopBar(
                feedMode = feedMode,
                connectionStatus = connectionStatus,
                layoutMode = layoutMode,
                canThread = viewModel.feedSupportsThreading(feedMode),
                autoLoad = autoLoad,
                showReposts = showReposts,
                showReplies = showReplies,
                popularFilter = popularFilter,
                showEngagementStats = showEngagementStats,
                globalShowsEveryone = globalShowsEveryone,
                globalFeedLanguages = globalFeedLanguages,
                // Reads the setting at tap time; leaving the Web of Trust
                // goes through the warning (the only one), coming back does not.
                onToggleTrustScope = {
                    if (viewModel.globalShowsEveryone.value) viewModel.setGlobalShowsEveryone(false)
                    else showGlobalEveryoneWarning = true
                },
                onSetGlobalLanguages = viewModel::setGlobalFeedLanguages,
                scopeGlobal = scopeGlobal,
                onScopeFollowing = { viewModel.setScope(feedMode, global = false) },
                onScopeGlobal = { viewModel.setScope(feedMode, global = true) },
                pollStatus = pollStatus,
                onSetPollStatus = viewModel::setPollStatus,
                onModeChange = viewModel::setFeedMode,
                onCycleLayoutMode = {
                    layoutAnchor = captureLayoutAnchor()?.let { it to layoutMode }
                    viewModel.cycleLayoutMode()?.let { layoutNote.show(feedLayoutNote(it)) }
                },
                onToggleAutoLoad = viewModel::toggleAutoLoad,
                onToggleReposts = viewModel::toggleShowReposts,
                onToggleReplies = viewModel::toggleShowReplies,
                onSetPopularFilter = viewModel::setPopularFilter,
                onToggleEngagementStats = viewModel::toggleShowEngagementStats,
                onEditFeeds = { showFeedMenuEditor = true },
                onOpenDashboard = onOpenDashboard,
                newPostsCount = if (showNewPosts) pendingCount else if (showAbove) newAbove else 0,
                onLoadNewPosts = if (showNewPosts) loadNewPosts else goUpToNew,
                newPostsAbove = !showNewPosts && showAbove,
                relaysChip = { com.nostrvault.ui.screens.feed.relays.RelaysChip(relaysViewModel) },
                groupsBar = if (hasGroupRelay) ({ com.nostrvault.ui.screens.feed.groups.GroupsFeedBar(groupsViewModel, onOpenGroups) }) else null,
                reelsClassic = reelsClassic,
                reelsChip = {
                    ReelsClassicButtons(
                        classic = reelsClassic,
                        searching = ReelsClassicSearchUi.open,
                        onClassic = {
                            ReelsClassicSearchUi.open = false
                            viewModel.setReelsClassic(!reelsClassic)
                        },
                        onSearch = { ReelsClassicSearchUi.open = !ReelsClassicSearchUi.open },
                    )
                },
            )
        },
        floatingActionButton = {
            // A read-only sign-in can't sign a post, so it gets no Post.
            // Nor does a group relay on Never Connect: a post there would have nowhere to go.
            if (canSign && !(feedMode == FeedMode.GROUPS && groupsPost == GroupsFeedPost.Nowhere)) FeedPostButton(
                feedMode = feedMode,
                modeComposer = modeComposer,
                meterLift = meterLift,
                onPost = postAction,
                // Relays and Groups: only a note, bound to its relays; no other post types.
                fanEnabled = feedMode != FeedMode.RELAYS && !(feedMode == FeedMode.GROUPS && hasGroupRelay),
                onPickType = { type ->
                    if (type.isAudio) audioPick = type else type.composer?.let(onComposeMode) ?: onCompose()
                },
            )
            PostFanAudioLauncher(audioPick, onOpenAudio = { viewModel.setFeedMode(FeedMode.MUSIC) }, onDone = { audioPick = null })
        },
    ) { padding ->
        Box(modifier = Modifier.fillMaxSize()) {
        PullToRefreshBox(
            // Hashtags shows its own spinner; the note list's refresh is not its.
            isRefreshing = isRefreshing && feedMode != FeedMode.HASHTAGS,
            onRefresh = {
                when (feedMode) {
                    FeedMode.HASHTAGS -> hashtagsViewModel.reload()
                    FeedMode.RELAYS -> relaysViewModel.reload()
                    FeedMode.GROUPS -> groupsViewModel.reload()
                    FeedMode.BY_PERSON -> byPersonViewModel.reload()
                    else -> viewModel.refresh()
                }
            },
            modifier = Modifier.fillMaxSize(),
        ) {
            if (feedMode == FeedMode.REELS) {
                ReelsFeed(
                    viewModel = viewModel,
                    profiles = allProfiles,
                    topInset = padding.calculateTopPadding(),
                    onProfile = onProfileClick,
                    // Reels are not in the feed's note list; register the note
                    // so the compose and thread screens can resolve it by id.
                    onReply = { note ->
                        viewModel.cacheNote(note)
                        onReply?.invoke(note.id) ?: onCompose()
                    },
                    onOpenNote = { note ->
                        viewModel.cacheNote(note)
                        onNoteClick(note.id)
                    },
                    onPost = if (canSign) ({ onComposeMode(com.nostrvault.ui.screens.ModeComposerKind.DIVINE) }) else null,
                    onShowGlobal = { viewModel.setScope(FeedMode.REELS, global = true) },
                )
            } else if (feedMode == FeedMode.MUSIC) {
                com.nostrvault.ui.screens.audio.AudioBrowserScreen(
                    actions = com.nostrvault.ui.screens.music.MusicActions(
                        onShare = onComposeText,
                        onOpenProfile = onProfileClick,
                        npubToHex = viewModel::npubToHex,
                        followedPubkeys = { viewModel.followedPubkeys.value.toSet() },
                        blockedPubkeys = viewModel.blockedPubkeys,
                    ),
                    contentPadding = padding,
                )
            } else if (feedMode == FeedMode.RELAYS) {
                com.nostrvault.ui.screens.feed.relays.RelaysFeed(
                    viewModel = relaysViewModel,
                    listState = relaysListState,
                    contentPadding = PaddingValues(
                        top = padding.calculateTopPadding(),
                        bottom = padding.calculateBottomPadding() + listLift,
                    ),
                    onNoteClick = onNoteClick,
                    onArticleClick = onArticleClick,
                    onProfileClick = openProfile,
                    onReply = onReply ?: { _ -> onCompose() },
                    onQuote = onQuote ?: {},
                )
            } else if (feedMode == FeedMode.GROUPS) {
                com.nostrvault.ui.screens.feed.groups.GroupsFeed(
                    viewModel = groupsViewModel,
                    contentPadding = PaddingValues(top = padding.calculateTopPadding(), bottom = padding.calculateBottomPadding() + listLift),
                    everyone = globalShowsEveryone,
                    onToggleTrustScope = {
                        if (viewModel.globalShowsEveryone.value) viewModel.setGlobalShowsEveryone(false) else showGlobalEveryoneWarning = true
                    },
                    onOpenGroups = onOpenGroups,
                    onNoteClick = onNoteClick,
                    onArticleClick = onArticleClick,
                    onProfileClick = openProfile,
                    onReply = onReply ?: { _ -> onCompose() },
                    onQuote = onQuote ?: {},
                )
            } else if (feedMode == FeedMode.BY_PERSON) {
                com.nostrvault.ui.screens.feed.byperson.ByPersonFeed(
                    viewModel = byPersonViewModel, feed = viewModel, sheets = sheets,
                    contentPadding = PaddingValues(top = padding.calculateTopPadding(), bottom = padding.calculateBottomPadding() + listLift),
                    onNoteClick = onNoteClick,
                    onArticleClick = onArticleClick,
                    onProfileClick = openProfile,
                    onReply = onReply ?: { _ -> onCompose() },
                    onQuote = onQuote ?: {},
                )
            } else if (feedMode == FeedMode.HASHTAGS) {
                HashtagsFeed(
                    viewModel = hashtagsViewModel,
                    listState = hashtagsListState,
                    contentPadding = PaddingValues(
                        top = padding.calculateTopPadding(),
                        bottom = padding.calculateBottomPadding() + listLift,
                    ),
                    layoutMode = layoutMode,
                    onNoteClick = onNoteClick,
                    onArticleClick = onArticleClick,
                    onProfileClick = openProfile,
                    onReply = onReply ?: { _ -> onCompose() },
                    onQuote = onQuote ?: {},
                    // Not in the feed's note list; register the note so the
                    // thread and compose screens resolve it by id, as Reels does.
                    onCacheNote = viewModel::cacheNote,
                )
            } else if (feedMode == FeedMode.MARKETPLACE) {
                MarketplaceGrid(
                    listings = marketListings,
                    selectedCategory = marketCategory,
                    profiles = allProfiles,
                    isLoading = marketLoading,
                    contentPadding = padding,
                    onSelectCategory = viewModel::selectMarketCategory,
                    onListingClick = { openListing = it },
                    onRefresh = viewModel::refreshMarketplace,
                    onNeedProfiles = viewModel::fetchMissingProfiles,
                    onAppear = viewModel::loadMarketplaceIfNeeded,
                    followSetIsEmpty = marketFollowSetIsEmpty,
                    loadFailed = marketLoadFailed,
                    scopeFollowing = !scopeGlobal,
                    onShowGlobal = { viewModel.setScope(FeedMode.MARKETPLACE, global = true) },
                    globalWarningPending = marketGlobalWarning,
                    onConfirmGlobal = viewModel::confirmMarketGlobal,
                    onCancelGlobal = viewModel::cancelMarketGlobal,
                )
            } else if (feedMode == FeedMode.LIVE) {
                LiveGrid(
                    streams = liveStreams,
                    profiles = allProfiles,
                    isLoading = liveLoading,
                    contentPadding = padding,
                    // The tapped stream is handed over whole rather than looked
                    // up again by id: a kind-30311 event is replaceable and
                    // short-lived, so the copy the grid was showing is the one
                    // to play. LiveStreamHost draws the player over the app.
                    onStreamClick = { com.nostrvault.ui.components.LiveStreamRouter.open(it) },
                    onRefresh = viewModel::refreshLive,
                    loadFailed = liveLoadFailed,
                    scopeFollowing = !scopeGlobal,
                    onShowGlobal = { viewModel.setScope(FeedMode.LIVE, global = true) },
                    followSetIsEmpty = liveFollowSetIsEmpty,
                    globalGate = liveGlobalGate,
                )
            } else if (!hasAnyNotes && isRelayImporting) {
                // The relay is busy importing ("Keep it running"), so nothing
                // loads until it's back. iOS FeedView.importingFeedView.
                ImportingFeedPlaceholder(relayImportStatus)
            } else if (
                (isFollowSetFeed && followPlaceholder == FollowingFeedPlaceholder.LOADING) ||
                (feedMode == FeedMode.DISCOVERY && isLoadingExtendedNetwork && notes.isEmpty()) ||
                (feedMode == FeedMode.POPULAR && isLoadingPopular && notes.isEmpty())
            ) {
                // Follows, Discover's network or Popular's ranking still on
                // their way: shimmer rows where the notes will land, gone as
                // soon as the first ones do. Was a spinner with "Synchronizing",
                // "Analyzing Network" or "Finding Popular Notes".
                FeedLoadingSkeleton()
            } else if (isFollowSetFeed && followPlaceholder == FollowingFeedPlaceholder.EMPTY) {
                // iOS emptyStateView: while the relay boots, say that rather
                // than asking someone to follow people.
                if (isRelayBooting) {
                    RelayStartingPlaceholder(relayBootStatus)
                } else {
                    EmptyFeedPlaceholder(FeedMode.FOLLOWING, onRefresh = viewModel::refresh)
                }
            } else if (feedMode == FeedMode.ARTICLES || feedMode == FeedMode.RECIPES) {
                ArticleList(
                    mode = feedMode,
                    notes = notes,
                    profiles = allProfiles,
                    isRefreshing = isRefreshing,
                    contentPadding = padding,
                    onArticleClick = onArticleClick,
                    onRefresh = viewModel::refresh,
                    scopeFollowing = !scopeGlobal,
                    onShowGlobal = { viewModel.setScope(feedMode, global = true) },
                    loadFailed = feedMode == FeedMode.RECIPES && feedRelaysUnreachable && !isLoadingFeed,
                )
            } else if (feedMode == FeedMode.MEDIA) {
                MediaFeedGrid(
                    notes = mediaNotes,
                    scopeFollowing = !scopeGlobal,
                    isRefreshing = isRefreshing,
                    isLoadingMore = isLoadingMore,
                    contentPadding = padding,
                    onNoteClick = onNoteClick,
                    onLoadMore = viewModel::loadMore,
                )
            } else if (notes.isEmpty() && (isRefreshing || (isLoadingFeed && !(feedMode == FeedMode.DISCOVERY && isRelayBooting)))) {
                // Five skeleton rows whenever the feed is loading with nothing
                // to show yet, first load included (iOS FeedView "Loading
                // header"); the empty states wait until loading ends.
                SkeletonFeed(count = 5)
            } else if (notes.isEmpty() && feedMode == FeedMode.POLLS) {
                // iOS PollsEmptyStateView: the title follows the status filter,
                // and the button posts a poll rather than refreshing.
                EmptyFeedPlaceholder(
                    feedMode,
                    onRefresh = postAction,
                    titleOverride = when (pollStatus) {
                        com.nostrvault.data.model.PollStatusFilter.ALL -> "No polls yet"
                        com.nostrvault.data.model.PollStatusFilter.OPEN -> "No open polls"
                        com.nostrvault.data.model.PollStatusFilter.CLOSED -> "No closed polls"
                    },
                    subtitleOverride = if (scopeGlobal) "Polls from across Nostr show up here"
                    else "Polls from people you follow show up here",
                    actionLabel = "Post a poll",
                )
            } else if (notes.isEmpty() && feedMode == FeedMode.DISCOVERY && isRelayBooting) {
                // iOS emptyDiscoveryStateView while the relay boots.
                RelayStartingPlaceholder(relayBootStatus)
            } else if (notes.isEmpty() && feedMode == FeedMode.UNDERRATED) {
                // Underrated alone: a follows-only web offers to build the
                // wider network instead of a Refresh that cannot help.
                val underratedReason by viewModel.underratedEmptyReason.collectAsState()
                val widerNetworkBuilding by viewModel.widerNetworkBuilding.collectAsState()
                LaunchedEffect(Unit) { viewModel.refreshImportJobs() }
                UnderratedEmptyPlaceholder(
                    reason = underratedReason,
                    building = widerNetworkBuilding,
                    onRefresh = viewModel::refresh,
                    onBuildWiderNetwork = viewModel::buildWiderNetwork,
                )
            } else if (notes.isEmpty()) {
                // "Analyzing your extended network..." is only true while it is
                // actually analyzing. Once it has finished and come back with
                // nobody, say which of the two things happened: you follow
                // nobody (yours to fix), or the relays returned no follow lists
                // (not yours). Telling someone with 400 follows to follow more
                // people reads as the feature being broken by them.
                EmptyFeedPlaceholder(
                    feedMode,
                    onRefresh = viewModel::refresh,
                    subtitleOverride = if (feedMode == FeedMode.DISCOVERY && !isLoadingExtendedNetwork) {
                        DiscoveryEmptySubtitle.of(followedPubkeys.isNotEmpty(), trustGraphReady, extendedNetworkFound)
                    } else if (feedMode == FeedMode.GLOBAL && !globalShowsEveryone && !trustGraphReady) {
                        // Global fails closed without the trust graph; say so
                        // rather than "waiting for notes" over a full inbox.
                        // Someone who has just followed waits for the relay's
                        // next rebuild, not for a follow (iOS waitsForFirstFollow).
                        if (noWebOfTrustYet && followedPubkeys.isEmpty()) {
                            "Follow people to build your web of trust"
                        } else {
                            "Building your Web of Trust\u2026 Tap the shield to see everyone"
                        }
                    } else if (feedMode == FeedMode.GLOBAL && globalFeedLanguages.isNotEmpty()) {
                        "Nothing in ${FeedLanguage.summary(globalFeedLanguages)} yet"
                    } else {
                        null
                    },
                )
            } else {
                FeedNoteList(
                    viewModel = viewModel,
                    listState = listState,
                    keepsTapRoom = { keepsRoom },
                    padding = padding,
                    meterLift = listLift,
                    threadLineAnchor = threadLineAnchor,
                    isThreaded = isThreaded,
                    feedThreadsState = feedThreadsState,
                    notes = notes,
                    allProfiles = allProfiles,
                    expandedNote = expandedNote,
                    threadFolds = threadFolds,
                    unavailableNoteIdsState = unavailableNoteIdsState,
                    isLoadingMore = isLoadingMore,
                    feedAvatarMenu = feedAvatarMenu,
                    sheets = sheets,
                    openProfile = openProfile,
                    onNoteClick = onNoteClick,
                    onArticleClick = onArticleClick,
                    onReply = onReply,
                    onQuote = onQuote,
                    onCompose = onCompose,
                )
            }
        }

            // Floating "New Posts" pill. It folds away with the bars, rising
            // back under the top bar; folded, the small pill in the top bar's
            // row stands in for it (iOS `NewPostsFold`).
            // The fold is read in FoldBlocked, so its flip never recomposes the feed.
            if (showNewPosts) FoldBlocked(
                whenFolded = true,
                modifier = Modifier
                    .align(Alignment.TopCenter)
                    .padding(top = padding.calculateTopPadding() + 12.dp)
                    .zIndex(1f)
                    .newPostsFold(),
            ) {
                NewPostsPill(count = pendingCount, onClick = loadNewPosts)
            }
            if (showAbove) FoldBlocked(
                whenFolded = true,
                modifier = Modifier
                    .align(Alignment.TopCenter)
                    .padding(top = padding.calculateTopPadding() + 12.dp)
                    .zIndex(1f)
                    .newPostsFold(),
            ) {
                NewPostsPill(count = newAbove, onClick = goUpToNew, label = FeedStayPut.aboveLabel(newAbove))
            }
            // Fill your feed: its cards, the meter on Post's row, the profile card.
            val guideFollows by viewModel.feedServiceRef.followedPubkeys.collectAsState()
            com.nostrvault.vaultguide.FillYourFeedOverlay(
                profiles = allProfiles,
                bottomInset = com.nostrvault.ui.navigation.FloatingButtonRow.rowBottom,
                isFollowing = { it in guideFollows },
                onToggleFollow = { viewModel.toggleFollowFromGuide(it) },
                onUnfollow = { viewModel.unfollowFromGuide(it) },
                loadProfileCard = { viewModel.loadProfileCard(it) },
                onOpenFullProfile = onProfileClick,
            )
        }
    }

    FeedScreenSheets(
        sheets = sheets,
        viewModel = viewModel,
        notes = notes, findNote = byPersonViewModel::findNote,
        allProfiles = allProfiles,
        feedMode = feedMode,
        openProfile = openProfile,
        onProfileClick = onProfileClick,
        onMessageUser = onMessageUser,
    )
}
