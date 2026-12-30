package com.nostrvault.ui.screens

import com.nostrvault.ui.components.isUncarded
import com.nostrvault.ui.components.postRow
import androidx.compose.foundation.layout.PaddingValues
import com.nostrvault.ui.navigation.FloatingNavBarInset
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.DragInteraction
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import com.nostrvault.ui.components.AvatarTrustGate
import com.nostrvault.ui.components.OutsideWebFoldRow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.data.model.*
import com.nostrvault.service.FeedFilterEngine
import com.nostrvault.ui.components.*
import com.nostrvault.data.local.ReactionPick
import androidx.compose.ui.text.font.FontFamily
import com.nostrvault.ui.theme.*
import kotlinx.coroutines.flow.*
import java.util.*

/**
 * Thread view for a single note with parent chain, nested replies,
 * tap-to-focus navigation, and depth-based collapsing.
 * Port of NoteDetailView.swift.
 */

// ── Screen ──────────────────────────────────────────────────────

@OptIn(ExperimentalMaterial3Api::class, ExperimentalFoundationApi::class)
@Composable
fun NoteDetailScreen(
    noteId: String,
    onProfileClick: (String) -> Unit,
    onNoteClick: (String) -> Unit,
    /** Where a quoted long-form post opens; the note screen would show its Markdown source. */
    onArticleClick: (String) -> Unit,
    onReply: (String) -> Unit,
    onQuote: (String) -> Unit,
    onBack: () -> Unit,
    viewModel: NoteDetailViewModel = hiltViewModel(),
) {
    val note by viewModel.note.collectAsState()
    val parentNotes by viewModel.parentNotes.collectAsState()
    val allReplies by viewModel.allReplies.collectAsState()
    val otherResponses by viewModel.otherResponses.collectAsState()
    val isLoadingNote by viewModel.isLoadingNote.collectAsState()
    val isLoadingParents by viewModel.isLoadingParents.collectAsState()
    val parentNotFound by viewModel.parentNotFound.collectAsState()
    val isLoadingReplies by viewModel.isLoadingReplies.collectAsState()
    val isRefreshing by viewModel.isRefreshing.collectAsState()
    val engagementDetails by viewModel.engagementDetails.collectAsState()
    val perNoteEngagement by viewModel.perNoteEngagement.collectAsState()
    val profiles by viewModel.profiles.collectAsState()
    val quotedNotesCache by viewModel.quotedNotesCache.collectAsState()
    val colors = LocalNostrVaultColors.current
    val listState = rememberLazyListState()
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    val density = LocalDensity.current

    // The currently focused note (hero). Starts as the original note,
    // tapping a parent or reply refocuses the thread around it.
    var focusedNoteId by remember { mutableStateOf(noteId) }

    // Replies and the conversation above drawn as condensed lines, the same
    // lines the threaded feed uses. The note you are reading always stays full
    // size with its action bar, so replying is still one tap: that is what the
    // old compact mode got wrong (iOS #56). Remembered across threads.
    // iOS: @AppStorage("thread.condensedReplies").
    val threadPrefs = remember { context.getSharedPreferences(THREAD_PREFS, android.content.Context.MODE_PRIVATE) }
    var condensedReplies by remember { mutableStateOf(threadPrefs.getBoolean(KEY_CONDENSED_REPLIES, false)) }

    // Fetch any embedded quoted notes (nostr:note1.../nevent1...) referenced by
    // the focal note, its ancestors, or replies, plus their authors' profiles.
    LaunchedEffect(note, parentNotes, allReplies) {
        val quotedIds = buildList {
            note?.let { addAll(it.quotedEventIds) }
            parentNotes.forEach { addAll(it.quotedEventIds) }
            allReplies.forEach { addAll(it.quotedEventIds) }
        }.distinct()
        if (quotedIds.isNotEmpty()) viewModel.fetchMissingQuotedNotes(quotedIds)
    }
    LaunchedEffect(note, parentNotes, allReplies, quotedNotesCache) {
        val quotedIds = buildList {
            note?.let { addAll(it.quotedEventIds) }
            parentNotes.forEach { addAll(it.quotedEventIds) }
            allReplies.forEach { addAll(it.quotedEventIds) }
        }.distinct()
        if (quotedIds.isNotEmpty()) viewModel.fetchMissingQuotedProfiles(quotedIds)
    }

    // Engagement sheet states
    // Which list is open and whose: a null note id is the focused note
    // (its own engagement fetch), any other id a note elsewhere in the thread
    // (the thread-wide batch).
    var engagementSheet by remember { mutableStateOf<EngagementSheetTarget?>(null) }

    // Emoji picker / zap / broadcast targets — any note in the thread, not
    // just the hero (parents and replies have the same action bar).
    var emojiTargetNote by remember { mutableStateOf<FeedNote?>(null) }
    var zapTargetNote by remember { mutableStateOf<FeedNote?>(null) }
    val zapSheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    var broadcastTargetNote by remember { mutableStateOf<FeedNote?>(null) }
    // The post bar's Web of Trust button: the author whose map is open.
    var trustWebAuthor by remember { mutableStateOf<String?>(null) }
    val openTrustWeb: (String) -> Unit = { author -> trustWebAuthor = author }
    val broadcastSheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)

    // Moderation confirmations. These hold the note they were opened for rather
    // than a flag, because the overflow menu is now on every note on this screen
    // and not only on the focused one. Acting on the focused note still leaves
    // the screen — there is nothing left to look at; acting on a reply does not.
    var deleteTarget by remember { mutableStateOf<FeedNote?>(null) }
    var blockTarget by remember { mutableStateOf<FeedNote?>(null) }
    var reportTarget by remember { mutableStateOf<FeedNote?>(null) }

    val blockedPubkeys by viewModel.blockedPubkeys.collectAsState()
    val muteRules by viewModel.muteRules.collectAsState()
    val ownHex = setOfNotNull(viewModel.activeHexPubkey.ifEmpty { null })
    val trustedPubkeys by viewModel.trustedPubkeys.collectAsState()
    val openedRepost by viewModel.openedRepost.collectAsState()
    // Replies from outside your web stay folded until opened (TrustGate).
    var showOutsideReplies by rememberSaveable(noteId) { mutableStateOf(false) }

    // Derive focused note, parents, and direct replies from focusedNoteId
    val focusedNote = remember(focusedNoteId, note, allReplies) {
        if (focusedNoteId == noteId) note
        else allReplies.find { it.id == focusedNoteId }
            ?: parentNotes.find { it.id == focusedNoteId }
            ?: note
    }

    // Whether the note shown full size is by someone you blocked, read from
    // the live block list so a block made anywhere on this page applies at
    // once. iOS: NoteDetailView.focusedNoteBlockState (#676).
    val focusedBlockState = remember(focusedNote, focusedNoteId, blockedPubkeys) {
        focusedNote?.let { BlockedPeople.focusedNote(it.pubkey, isOpenedNote = focusedNoteId == noteId, blocked = blockedPubkeys) }
            ?: BlockedPeople.FocusedNote.SHOWN
    }
    val showsBlockedPlaceholder = focusedBlockState == BlockedPeople.FocusedNote.PLACEHOLDER

    // Blocked the author of the reply you tapped into: back to the note you
    // opened, as the reply itself is now hidden.
    LaunchedEffect(focusedBlockState) {
        if (focusedBlockState == BlockedPeople.FocusedNote.BACK_TO_OPENED) focusedNoteId = noteId
    }

    val dynamicParents = remember(focusedNoteId, parentNotes, allReplies, note) {
        if (focusedNoteId == noteId) {
            parentNotes
        } else {
            // Build parent chain up to focusedNoteId
            focusedParentChain(focusedNoteId, parentNotes + listOfNotNull(note) + allReplies)
        }
    }

    // Muted words: one row with Show, from the first post that holds one (ThreadMutes).
    val mutes = remember(muteRules, ownHex, blockedPubkeys) { ThreadMutes(muteRules, ownHex, blockedPubkeys) }
    val chain = remember(dynamicParents, focusedNote) { dynamicParents + listOfNotNull(focusedNote) }
    val chainIds = remember(chain) { chain.map { it.effectiveEventId } }
    LaunchedEffect(chainIds) { viewModel.mutedReveal.keep(chainIds) }
    val showsMuted = viewModel.mutedReveal.isShown(chainIds)
    val mutedCut = remember(showsMuted, mutes, chain) { if (showsMuted) null else mutes.cut(chain) }

    // Notes above it by someone you blocked are left out, and so is what the row stands for.
    val shownParents = remember(dynamicParents, blockedPubkeys, mutedCut) {
        BlockedPeople.visibleNotes(dynamicParents.take(mutedCut ?: dynamicParents.size), blockedPubkeys) { it.pubkey }
    }

    // Effective id redirects kind-6 reposts to the reposted event, whose
    // replies are what actually exist on relays.
    val replyTargetId = focusedNote?.effectiveEventId ?: noteId

    // Every reply under the opened note, at any depth, through the feed's
    // block rule and spam check; nothing else is folded (iOS #1085).
    val threadReplies = remember(replyTargetId, allReplies, parentNotes, note, mutes) {
        val byId = (parentNotes + listOfNotNull(note) + allReplies).associateBy { it.id }
        ThreadReplyVisibility.shown(
            targetId = replyTargetId,
            pool = allReplies,
            hidden = { n -> mutes.leavesOut(n) { id -> byId[id]?.pubkey ?: viewModel.findNote(id)?.pubkey } },
        )
    }
    // Strangers' replies, and everything under them, fold under "Outside
    // your web" (TrustGate): you, the note's author and the one you are
    // reading always show.
    val threadAlways = remember(note?.pubkey, focusedNote?.pubkey) {
        setOfNotNull(viewModel.activeHexPubkey.ifEmpty { null }, note?.pubkey, focusedNote?.pubkey)
    }
    val (insideReplies, outsideReplies) = remember(threadReplies, trustedPubkeys, threadAlways) {
        TrustGate.splitThread(threadReplies, trustedPubkeys, threadAlways)
    }
    // The placeholder takes the opened note's replies and quotes with it, and so does the muted words row.
    val heroHidden = showsBlockedPlaceholder || mutedCut != null
    val openReplies = when {
        heroHidden -> emptyList()
        showOutsideReplies -> threadReplies
        else -> insideReplies
    }
    val mutedFold = remember(showsMuted, mutes, replyTargetId, openReplies) { if (showsMuted) null else mutes.fold(replyTargetId, openReplies) }
    val visibleReplies = remember(openReplies, mutedFold) {
        if (mutedFold == null) openReplies else openReplies.filter { it.id !in mutedFold.hidden }
    }
    val (insideResponses, outsideResponses) = remember(otherResponses, blockedPubkeys, muteRules, heroHidden, trustedPubkeys, threadAlways) {
        if (heroHidden) emptyList<FeedNote>() to emptyList()
        else TrustGate.split(BlockedPeople.visibleNotes(otherResponses, blockedPubkeys) { it.pubkey }
            .filterNot { FeedFilterEngine.mutedFor(it, muteRules, ownHex) }, trustedPubkeys, threadAlways) { it.pubkey }
    }
    val shownResponses = if (showOutsideReplies) insideResponses + outsideResponses else insideResponses
    val outsideCount = if (heroHidden) 0 else outsideReplies.size + outsideResponses.size

    val directReplies = remember(replyTargetId, visibleReplies) {
        visibleReplies.filter { it.parentEventId == replyTargetId }.sortedBy { it.createdAt }
    }
    // The reply tree, worked out once per reply list rather than per row or
    // per recomposition: full mode's rows, condensed mode's lines and counts.
    val replyRows = remember(replyTargetId, visibleReplies, condensedReplies) {
        if (condensedReplies) emptyList() else ThreadReplyRows.build(replyTargetId, visibleReplies)
    }
    val condensedTree = remember(replyTargetId, visibleReplies, condensedReplies) {
        if (condensedReplies) FeedThreadGrouping.replyTree(replyTargetId, visibleReplies) else emptyList()
    }
    // Where the muted words row goes among the replies drawn; their count is after the last.
    val mutedAt = mutedFold?.rowIndex(if (condensedReplies) condensedTree.map { it.id } else replyRows.map { it.id }) ?: -1
    val condensedReplyCounts = remember(visibleReplies, condensedReplies) {
        if (condensedReplies) ThreadReplyRows.replyCounts(visibleReplies) else emptyMap()
    }

    // Re-fetch engagement when focus changes; when refocusing inside the
    // thread also pull replies that tag only that note, since legacy clients
    // skip the root tag (iOS fetchRepliesForNote parity).
    LaunchedEffect(focusedNoteId) {
        val target = focusedNote?.effectiveEventId ?: focusedNoteId
        viewModel.fetchEngagement(target)
        if (focusedNoteId != noteId) viewModel.fetchRepliesForFocus(target)
    }

    // The hero's place in the list: after the loading row while the notes
    // above it load, then after the parent cards, or after the one card of
    // condensed lines.
    val missingRow = if (parentNotFound && !isLoadingParents) 1 else 0
    val heroIndex = when {
        isLoadingParents -> if (note?.parentEventId != null) 1 else 0
        condensedReplies -> missingRow + if (shownParents.isEmpty()) 0 else 1
        else -> missingRow + shownParents.size
    }
    val currentHeroIndex by rememberUpdatedState(heroIndex)
    val viewportHeight by remember { derivedStateOf { listState.layoutInfo.viewportSize.height } }

    // Set once the reader scrolls or picks another note; until then the
    // opened note is kept at the top as the thread above it loads.
    var readerTookOver by remember { mutableStateOf(false) }
    LaunchedEffect(listState) {
        listState.interactionSource.interactions.collect {
            if (it is DragInteraction.Start) readerTookOver = true
        }
    }

    // Puts the note you opened on the tap line (TapAnchor: 20 dp under the
    // top buttons, the list's top padding), with the posts it answers
    // scrollable above. A root note already sits there at rest. Runs again whenever the content above it
    // changes (history arriving, the layout switching, the screen size
    // settling), until the reader scrolls: a single jump was undone by
    // whatever loaded next, and the opened reply ended up down the screen.
    // iOS #282, #306. The first landing is instant, before the thread has
    // been seen; a later one (history arriving late) glides instead of jumping.
    var hasLanded by remember { mutableStateOf(false) }
    LaunchedEffect(isLoadingParents, heroIndex, viewportHeight, note != null) {
        if (readerTookOver || isLoadingParents || note == null || heroIndex == 0) return@LaunchedEffect
        suspend fun land() {
            if (readerTookOver || heroIndex >= listState.layoutInfo.totalItemsCount) return
            // Offset 0 is the top of the list's content: the tap line.
            val there = listState.layoutInfo.visibleItemsInfo.firstOrNull { it.index == heroIndex }?.offset == 0
            if (there) return
            if (hasLanded) listState.animateScrollToItem(heroIndex)
            else listState.scrollToItem(heroIndex)
            hasLanded = true
        }
        // Next frame, once the revealed history has laid out, and once more
        // after images above have had a moment to size themselves.
        withFrameNanos { }
        land()
        kotlinx.coroutines.delay(400)
        land()
    }

    // A note picked in the thread becomes the hero and scrolls to the tap line.
    LaunchedEffect(focusedNoteId) {
        if (!readerTookOver) return@LaunchedEffect // the opened note: the landing above handles it
        // Allow layout to settle after recomposition
        kotlinx.coroutines.delay(250)
        val index = currentHeroIndex
        if (index in 0 until listState.layoutInfo.totalItemsCount) {
            listState.animateScrollToItem(index)
        }
    }

    fun scrollToNote(targetId: String) {
        readerTookOver = true
        focusedNoteId = targetId
        // LaunchedEffect(focusedNoteId) handles the actual scroll after recomposition
    }

    // Delete confirmation dialog
    deleteTarget?.let { target ->
        AlertDialog(
            onDismissRequest = { deleteTarget = null },
            title = { Text("Delete Post", color = PrimaryText) },
            text = { Text("Request deletion of this post? Not all relays honor NIP-09 deletion requests.", color = SecondaryText) },
            confirmButton = {
                TextButton(
                    onClick = {
                        viewModel.deleteNote(target.id)
                        deleteTarget = null
                        if (target.id == focusedNote?.id) onBack()
                    },
                    colors = ButtonDefaults.textButtonColors(contentColor = LikeRed),
                ) { Text("Delete") }
            },
            dismissButton = {
                TextButton(onClick = { deleteTarget = null }) { Text("Cancel", color = SecondaryText) }
            },
            containerColor = SecondaryGroupedBg,
        )
    }

    // Block confirmation dialog
    blockTarget?.let { target ->
        AlertDialog(
            onDismissRequest = { blockTarget = null },
            title = { Text("Block User", color = PrimaryText) },
            text = { Text("Block this user? Their posts will be hidden from your feed.", color = SecondaryText) },
            confirmButton = {
                TextButton(
                    onClick = {
                        // Stays on the page: the opened note turns into a
                        // placeholder, a tapped-into reply hands focus back.
                        viewModel.blockUser(target.pubkey)
                        blockTarget = null
                    },
                    colors = ButtonDefaults.textButtonColors(contentColor = LikeRed),
                ) { Text("Block") }
            },
            dismissButton = {
                TextButton(onClick = { blockTarget = null }) { Text("Cancel", color = SecondaryText) }
            },
            containerColor = SecondaryGroupedBg,
        )
    }

    // Report content dialog (NIP-56 reason picker + auto-block)
    reportTarget?.let { target ->
        UGCReportDialog(
            onReport = { reason, description ->
                viewModel.reportNote(target.effectiveEventId, target.pubkey, reason, description)
                reportTarget = null
                if (target.id == focusedNote?.id) onBack()
            },
            onDismiss = { reportTarget = null },
        )
    }

    // A stranger's avatar draws their constellation; their picture never loads (AvatarGate.kt).
    AvatarTrustGate(trustedPubkeys, threadAlways) {
    GlassScaffold(
        toolbar = {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier
                    .fillMaxWidth()
                    .statusBarsPadding()
                    .padding(horizontal = 12.dp, vertical = 8.dp),
            ) {
                // Leading pill: back button
                GlassPill {
                    IconButton(onClick = onBack, modifier = Modifier.size(40.dp)) {
                        Icon(NostrVaultIcons.Back, "Back", tint = PrimaryText, modifier = Modifier.size(25.dp))
                    }
                }

                Spacer(Modifier.weight(1f))

                // Trailing pill: condensed toggle + stats + reply + broadcast
                GlassPill {
                    // Condensed / full replies
                    IconButton(
                        onClick = {
                            condensedReplies = !condensedReplies
                            threadPrefs.edit().putBoolean(KEY_CONDENSED_REPLIES, condensedReplies).apply()
                        },
                        modifier = Modifier.size(40.dp),
                    ) {
                        Icon(
                            if (condensedReplies) NostrVaultIcons.ThreadedView else NostrVaultIcons.ExpandedView,
                            if (condensedReplies) "Condensed replies" else "Full replies",
                            tint = if (condensedReplies) colors.primary else SecondaryText,
                            modifier = Modifier.size(25.dp),
                        )
                    }
                    // Reply and Broadcast would act on the blocked note behind
                    // the placeholder, so they go with it (iOS 1d38f8be).
                    if (!heroHidden) {
                        // Reply
                        IconButton(onClick = { focusedNote?.let { onReply(it.effectiveEventId) } }, modifier = Modifier.size(40.dp)) {
                            Icon(NostrVaultIcons.Reply, "Reply", tint = SecondaryText, modifier = Modifier.size(25.dp))
                        }
                        // Broadcast
                        IconButton(onClick = { broadcastTargetNote = focusedNote }, modifier = Modifier.size(40.dp)) {
                            Icon(NostrVaultIcons.Relay, "Broadcast", tint = SecondaryText, modifier = Modifier.size(25.dp))
                        }
                    }
                }
            }
        },
    ) { padding ->
        if (isLoadingNote) {
            // Only while the fetch-by-id fallback runs for an uncached note.
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .fillMaxSize()
                    .padding(padding),
            ) {
                // iOS NoteDetailViewWrapper: spinner over "Fetching note...".
                Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    CircularProgressIndicator(color = colors.primary)
                    Text("Fetching note...", color = SecondaryText, modifier = Modifier.padding(16.dp))
                }
            }
        } else if (focusedNote == null) {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .fillMaxSize()
                    .padding(padding),
            ) {
                // iOS: warning triangle over "Could not find note".
                Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    Icon(NostrVaultIcons.Alert, contentDescription = null, tint = PrimaryText, modifier = Modifier.size(34.dp))
                    Text("Could not find note", color = PrimaryText, modifier = Modifier.padding(16.dp))
                }
            }
        } else {
            PullToRefreshBox(
                isRefreshing = isRefreshing,
                onRefresh = viewModel::refresh,
                modifier = Modifier.fillMaxSize(),
            ) {
            // The tap line is where the hero card starts: the content's top plus
            // the card's own gap. Clear of the bottom bar, which a pushed note keeps.
            val listTop = padding.calculateTopPadding() + TapAnchor.BELOW_TOOLBAR - HeroCardGap
            val listBottom = padding.calculateBottomPadding() + FloatingNavBarInset.height.value
            LazyColumn(
                state = listState,
                contentPadding = PaddingValues(
                    top = listTop,
                    bottom = listBottom,
                ),
                modifier = Modifier.fillMaxSize(),
            ) {
                // ── Parent chain ────────────────────────────────
                // Revealed atomically once loaded (iOS parity): a partial
                // cached chain growing above the viewport causes repeated
                // LazyColumn anchor jumps.
                if (isLoadingParents) {
                    if (note?.parentEventId != null) {
                        item(key = "parents_loading") {
                            InlineLoadingRow(text = "Loading thread…", color = colors.primary)
                        }
                    }
                } else if (condensedReplies) {
                    if (missingRow == 1) item(key = "parent_not_found") { ParentNotFoundRow() }
                    // The conversation above, one line per note, oldest at the top.
                    if (shownParents.isNotEmpty()) {
                        item(key = "parents_condensed") {
                            CondensedThreadCard {
                                for (parent in shownParents) {
                                    ThreadCondensedLine(
                                        note = parent,
                                        depth = 0,
                                        replyCount = 0,
                                        viewModel = viewModel,
                                        profiles = profiles,
                                        onProfileClick = onProfileClick,
                                        onTrustWeb = openTrustWeb,
                                        onTap = { scrollToNote(parent.id) },
                                    )
                                }
                            }
                        }
                    }
                } else {
                    if (missingRow == 1) item(key = "parent_not_found") { ParentNotFoundRow() }
                    items(shownParents, key = { "parent_${it.id}" }) { parent ->
                        val quotedNotesMap = remember(parent.id, parent.quotedEventIds, quotedNotesCache) {
                            parent.quotedEventIds.mapNotNull { qid ->
                                viewModel.quotedNoteFor(qid)?.let { qid to it }
                            }.toMap()
                        }
                        NoteCard(
                            note = parent,
                            avatarMenu = viewModel.avatarMenu,
                            profile = viewModel.profileFor(parent.pubkey),
                            profiles = profiles,
                            quotedNotes = quotedNotesMap,
                            isLiked = viewModel.isLiked(parent.effectiveEventId),
                            isReposted = viewModel.isReposted(parent.effectiveEventId),
                            isFocused = parent.id == focusedNoteId,
                            parentIsNext = true,
                            onNoteClick = { scrollToNote(parent.id) },
                            onArticleClick = onArticleClick,
                            onProfileClick = onProfileClick,
                            onLike = viewModel::likeNote,
                            onRepost = viewModel::repostNote,
                            onQuote = onQuote,
                            onReply = onReply,
                            // Tap zaps the default, hold picks an amount (as in the feed).
                            onZap = { viewModel.quickZap(parent) },
                            onLongPressZap = { zapTargetNote = parent },
                            onBroadcast = { broadcastTargetNote = parent },
                            onTrustWeb = if (viewModel.isOwnNote(parent.effectiveAuthor)) null else openTrustWeb,
                            isOwnNote = viewModel.isOwnNote(parent.pubkey),
                            onReport = { reportTarget = parent },
                            onBlock = { blockTarget = parent },
                            onDelete = { deleteTarget = parent },
                            onLongPressLike = { emojiTargetNote = parent },
                            // Its stats inside the card, under the actions (the hero's are in the hero card).
                            footer = if (parent.id == focusedNoteId) null else perNoteEngagement[parent.id]?.let { details ->
                                {
                                    ThreadNoteEngagementRow(
                                        details = details,
                                        onClick = { kind -> engagementSheet = EngagementSheetTarget(kind, parent.id) },
                                    )
                                }
                            },
                            modifier = Modifier.postRow(horizontal = ThreadSideInset, vertical = 0.dp),
                        )
                        // iOS stacks parent cards 12pt apart, no connector line; uncarded posts touch.
                        Spacer(Modifier.height(if (isUncarded) 0.dp else 12.dp))
                    }
                }

                // ── Hero note ───────────────────────────────────
                if (showsBlockedPlaceholder) item(key = "hero_blocked") {
                    BlockedNotePlaceholder(modifier = Modifier.postRow(horizontal = ThreadSideInset, vertical = 0.dp))
                } else if (mutedCut != null) item(key = "muted_thread") {
                    MutedThreadRow(viewModel.mutedReveal::show, Modifier.padding(horizontal = ThreadSideInset, vertical = HeroCardGap))
                } else item(key = "hero_${focusedNote!!.id}") {
                    HeroNoteCard(
                        note = focusedNote!!,
                        profile = viewModel.profileFor(focusedNote!!.pubkey),
                        reposter = openedRepost?.reposterFor(focusedNote),
                        profiles = profiles,
                        quotedNotes = remember(focusedNote!!.id, focusedNote!!.quotedEventIds, quotedNotesCache) {
                            focusedNote!!.quotedEventIds.mapNotNull { qid ->
                                viewModel.quotedNoteFor(qid)?.let { qid to it }
                            }.toMap()
                        },
                        stats = viewModel.statsFor(focusedNote!!.effectiveEventId),
                        engagement = engagementDetails,
                        isLiked = viewModel.isLiked(focusedNote!!.effectiveEventId),
                        isReposted = viewModel.isReposted(focusedNote!!.effectiveEventId),
                        isOwnNote = viewModel.isOwnNote(focusedNote!!.pubkey),
                        isFollowing = viewModel.isFollowing(focusedNote!!.pubkey),
                        themeColor = colors.primary,
                        onProfileClick = onProfileClick,
                        onNoteClick = onNoteClick,
                        onArticleClick = onArticleClick,
                        onLike = { viewModel.likeNote(focusedNote!!.effectiveEventId) },
                        onLongPressLike = { emojiTargetNote = focusedNote },
                        onRepost = { viewModel.repostNote(focusedNote!!.effectiveEventId) },
                        onQuote = { onQuote(focusedNote!!.effectiveEventId) },
                        onReply = { onReply(focusedNote!!.effectiveEventId) },
                        onFollow = { viewModel.followUser(focusedNote!!.pubkey) },
                        onUnfollow = { viewModel.unfollowUser(focusedNote!!.pubkey) },
                        onBlock = { blockTarget = focusedNote },
                        onDelete = { deleteTarget = focusedNote },
                        onReport = { reportTarget = focusedNote },
                        onReactionsClick = { engagementSheet = EngagementSheetTarget(EngagementSheetKind.REACTIONS, null) },
                        onRepostsClick = { engagementSheet = EngagementSheetTarget(EngagementSheetKind.REPOSTS, null) },
                        onZapsClick = { engagementSheet = EngagementSheetTarget(EngagementSheetKind.ZAPS, null) },
                        onZap = { focusedNote?.let(viewModel::quickZap) },
                        onLongPressZap = { zapTargetNote = focusedNote },
                        onShare = { shareNote(context, focusedNote!!) },
                        onBroadcast = { broadcastTargetNote = focusedNote },
                    )
                }

                // ── Replies: loading / empty / header ───────────
                if (heroHidden) {
                    // Nothing under the placeholder or the row: its replies went with it.
                } else if (isLoadingReplies && directReplies.isEmpty() && mutedFold == null) {
                    item(key = "replies_loading") {
                        InlineLoadingRow(text = "Loading replies…", color = colors.primary, verticalPadding = 24.dp)
                    }
                } else if (directReplies.isEmpty() && mutedFold == null && outsideCount > 0) {
                    // Every reply so far is from outside your web: just the fold.
                } else if (directReplies.isEmpty() && mutedFold == null) {
                    item(key = "replies_empty") {
                        Text(
                            text = "No replies yet",
                            color = SecondaryText,
                            fontSize = 13.sp,
                            fontFamily = FontFamily.Monospace,
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(vertical = 24.dp),
                            textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                        )
                    }
                } else {
                    // iOS: plain uppercase "REPLIES".
                    item(key = "replies_header") {
                        Text(
                            text = "REPLIES",
                            color = SecondaryText,
                            fontSize = 14.sp,
                            fontWeight = FontWeight.SemiBold,
                            letterSpacing = 0.5.sp,
                            modifier = Modifier.padding(start = 16.dp, end = 16.dp, top = 12.dp, bottom = 14.dp),
                        )
                    }
                }

                // ── Threaded replies ────────────────────────────
                // Condensed: one card of lines, nested under what they answer;
                // tap a line and it becomes the note you are reading, full size.
                if (condensedReplies) {
                    itemsIndexed(condensedTree, key = { _, entry -> "condensed_${entry.note.id}" }) { index, entry ->
                        CondensedThreadCardRow(CardSegment.of(index, condensedTree.size)) {
                            if (index == mutedAt) MutedRepliesRow(mutedFold, viewModel.mutedReveal::show, condensed = true)
                            ThreadCondensedLine(
                                note = entry.note,
                                depth = entry.depth,
                                replyCount = condensedReplyCounts[entry.note.id] ?: 0,
                                viewModel = viewModel,
                                profiles = profiles,
                                onProfileClick = onProfileClick,
                                onTrustWeb = openTrustWeb,
                                onTap = { scrollToNote(entry.note.id) },
                            )
                        }
                    }
                } else itemsIndexed(replyRows, key = { _, row -> row.id }) { index, row ->
                    if (index == mutedAt) MutedRepliesRow(mutedFold, viewModel.mutedReveal::show)
                    ThreadReplyRowItem(
                        row = row,
                        focusedNoteId = focusedNoteId,
                        themeColor = colors.primary,
                        viewModel = viewModel,
                        perNoteEngagement = perNoteEngagement,
                        profiles = profiles,
                        quotedNotesCache = quotedNotesCache,
                        onProfileClick = onProfileClick,
                        onArticleClick = onArticleClick,
                        onFocus = { id -> scrollToNote(id) },
                        onReply = onReply,
                        onQuote = onQuote,
                        onZapNote = viewModel::quickZap,
                        onLongPressZapNote = { zapTargetNote = it },
                        onBroadcastNote = { broadcastTargetNote = it },
                        onTrustWeb = openTrustWeb,
                        onModerateNote = { note, action ->
                            when (action) {
                                Moderation.REPORT -> reportTarget = note
                                Moderation.BLOCK -> blockTarget = note
                                Moderation.DELETE -> deleteTarget = note
                            }
                        },
                        onLongPressLikeNote = { emojiTargetNote = it },
                        onEngagementClick = { kind, id -> engagementSheet = EngagementSheetTarget(kind, id) },
                        modifier = Modifier.padding(horizontal = if (isUncarded) 0.dp else ThreadSideInset),
                    )
                }

                if (mutedFold != null && mutedAt == (if (condensedReplies) condensedTree.size else replyRows.size)) {
                    item(key = "muted_replies") { MutedRepliesRow(mutedFold, viewModel.mutedReveal::show) }
                }

                // ── Outside your web (TrustGate fold) ───────────
                if (outsideCount > 0) {
                    item(key = "outside_fold") {
                        OutsideWebFoldRow(
                            count = outsideCount,
                            expanded = showOutsideReplies,
                            accent = colors.primary,
                            onToggle = { showOutsideReplies = !showOutsideReplies },
                        )
                    }
                }

                // ── Quotes & highlights (below the fold) ─────────
                if (shownResponses.isNotEmpty()) {
                    item(key = "other_header") {
                        Text(
                            text = "Quotes & highlights",
                            color = PrimaryText,
                            fontSize = 15.sp,
                            fontWeight = FontWeight.Bold,
                            modifier = Modifier.padding(start = 16.dp, end = 16.dp, top = 20.dp, bottom = 8.dp),
                        )
                    }
                    items(shownResponses, key = { "other_${it.id}" }) { response ->
                        OtherResponseCard(
                            note = response,
                            profile = profiles[response.pubkey],
                            onClick = { if (response.kind == 1) onNoteClick(response.id) },
                        )
                    }
                }

                // Bottom spacer, and room under a short thread so the opened
                // note can scroll to the tap line with the posts it answers above
                // it. Without it a reply with few replies of its own stayed at
                // the bottom of the screen: there was nothing below to scroll into.
                item(key = "bottom_room") {
                    val room = if (shownParents.isNotEmpty()) {
                        TapAnchor.roomBelow(with(density) { viewportHeight.toDp() }, listTop, listBottom, min = 32.dp)
                    } else {
                        32.dp
                    }
                    Spacer(Modifier.height(room))
                }
            }
            }
        }
    }
    }

    // ── Bottom sheets ────────────────────────────────────────────
    engagementSheet?.let { target ->
        val details = if (target.noteId == null) engagementDetails else perNoteEngagement[target.noteId]
        if (target.noteId != null) {
            LaunchedEffect(target) { details?.let(viewModel::fetchEngagementProfiles) }
        }
        val dismiss = { engagementSheet = null }
        val sheetAlways = threadAlways + listOfNotNull(target.noteId?.let { viewModel.findNote(it)?.pubkey })
        when (target.kind) {
            EngagementSheetKind.REACTIONS -> ReactorsSheet(
                reactions = details?.reactions ?: emptyList(),
                profiles = profiles,
                onProfileClick = onProfileClick,
                onDismiss = dismiss,
                trusted = trustedPubkeys,
                always = sheetAlways,
                blocked = blockedPubkeys,
            )
            EngagementSheetKind.ZAPS -> ZappersSheet(
                zaps = details?.zaps ?: emptyList(),
                profiles = profiles,
                onProfileClick = onProfileClick,
                onDismiss = dismiss,
                trusted = trustedPubkeys,
                always = sheetAlways,
                blocked = blockedPubkeys,
            )
            EngagementSheetKind.REPOSTS -> RepostersSheet(
                reposts = details?.reposts ?: emptyList(),
                profiles = profiles,
                onProfileClick = onProfileClick,
                onDismiss = dismiss,
                trusted = trustedPubkeys,
                always = sheetAlways,
                blocked = blockedPubkeys,
            )
        }
    }
    emojiTargetNote?.let { target ->
        val emojiSheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
        val reactionActions = LocalReactionActions.current
        EmojiPickerSheet(
            sheetState = emojiSheetState,
            onDismiss = { emojiTargetNote = null },
            onSelectEmoji = { emoji ->
                viewModel.reactToNote(target.effectiveEventId, emoji)
                emojiTargetNote = null
            },
            onSelectCustom = { custom ->
                reactionActions?.pick?.invoke(target.effectiveEventId, ReactionPick.of(custom))
                emojiTargetNote = null
            },
        )
    }
    zapTargetNote?.let { target ->
        CustomZapSheet(
            sheetState = zapSheetState,
            defaultAmount = com.nostrvault.ui.components.quickZapSats(viewModel.configStoreRef.config.value.defaultZapAmount),
            onDismiss = { zapTargetNote = null },
            onZap = { amount, comment ->
                viewModel.zapNote(target, amount, comment)
                zapTargetNote = null
            },
        )
    }
    broadcastTargetNote?.let { target ->
        BroadcastSheet(
            note = target,
            sheetState = broadcastSheetState,
            feedService = viewModel.feedServiceRef,
            nostrService = viewModel.nostrServiceRef,
            configStore = viewModel.configStoreRef,
            onDismiss = { broadcastTargetNote = null },
            onProfileClick = { broadcastTargetNote = null; onProfileClick(it) },
        )
    }

    trustWebAuthor?.let { author ->
        TrustWebDialog(
            author = author,
            initialPath = null,
            onProfileClick = onProfileClick,
            onDismiss = { trustWebAuthor = null },
        )
    }
}

private const val THREAD_PREFS = "thread_view"
private const val KEY_CONDENSED_REPLIES = "condensedReplies"

/**
 * Parents and replies sit this far in from the screen's edges, lined up with
 * the focused card (iOS pads both .horizontal 16).
 */
internal val ThreadSideInset = 16.dp

/** Most parents drawn above a focused note, as FeedThreadGrouping and iOS (#3850) allow. */
internal const val MAX_FOCUSED_PARENTS = 64

/**
 * The notes above [focusedId], root first, walked by `parentEventId` through
 * [pool]. Thread events are not signature-checked, so a relay can send a
 * parent whose `e` points back into the chain: each id is visited once and
 * the walk stops at [maxDepth], so a loop ends instead of spinning the main
 * thread until it runs out of memory (crash review A2).
 */
internal fun focusedParentChain(
    focusedId: String,
    pool: List<FeedNote>,
    maxDepth: Int = MAX_FOCUSED_PARENTS,
): List<FeedNote> {
    val byId = HashMap<String, FeedNote>(pool.size)
    for (n in pool) byId.putIfAbsent(n.id, n)
    val chain = ArrayDeque<FeedNote>()
    val seen = hashSetOf(focusedId)
    var currentId = byId[focusedId]?.parentEventId
    while (currentId != null && chain.size < maxDepth && seen.add(currentId)) {
        val parent = byId[currentId] ?: break
        chain.addFirst(parent)
        currentId = parent.parentEventId
    }
    return chain.toList()
}
