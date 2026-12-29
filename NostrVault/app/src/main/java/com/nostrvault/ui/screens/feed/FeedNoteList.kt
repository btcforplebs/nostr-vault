package com.nostrvault.ui.screens.feed

import com.nostrvault.ui.components.postRow
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.snapshots.SnapshotStateMap
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.testTag
import androidx.compose.foundation.background
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.FeedThread
import com.nostrvault.ui.components.AvatarMenuActions
import com.nostrvault.ui.components.COLLAPSED_REPLY_LIMIT
import com.nostrvault.ui.components.CondensedQuoteActions
import com.nostrvault.ui.components.FeedThreadCard
import com.nostrvault.ui.components.RepostPlaceholder
import com.nostrvault.ui.components.TapAnchor
import com.nostrvault.ui.components.ThreadLineAnchor
import com.nostrvault.ui.components.rememberCondensedQuotes
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import com.nostrvault.ui.theme.*
import kotlinx.coroutines.launch

/**
 * The note list of the text feeds: threaded cards, or expanded rows (iOS FeedView's list).
 * State only the rows read ([feedThreadsState], [unavailableNoteIdsState], [expandedNote]) comes in as State, so a
 * change to it recomposes the rows here and not the whole FeedScreen; the list read it the same way when it lived
 * there.
 */
@Composable
internal fun FeedNoteList(
    viewModel: FeedViewModel,
    listState: LazyListState,
    /** Whether there is room for the open post below the list (keepsTapRoom). */
    keepsTapRoom: () -> Boolean,
    padding: PaddingValues,
    meterLift: Dp,
    threadLineAnchor: ThreadLineAnchor,
    isThreaded: Boolean,
    feedThreadsState: State<List<FeedThread>>,
    notes: List<FeedNote>,
    allProfiles: Map<String, FeedProfile>,
    expandedNote: MutableState<String?>,
    threadFolds: SnapshotStateMap<String, Boolean>,
    unavailableNoteIdsState: State<Set<String>>,
    isLoadingMore: Boolean,
    feedAvatarMenu: AvatarMenuActions?,
    sheets: FeedSheetState,
    openProfile: (String) -> Unit,
    onNoteClick: (String) -> Unit,
    onArticleClick: (String) -> Unit,
    onReply: ((String) -> Unit)?,
    onQuote: ((String) -> Unit)?,
    onCompose: () -> Unit,
) {
    val feedThreads by feedThreadsState
    val feedMode by viewModel.feedMode.collectAsState()
    val isLoadingFeed by viewModel.isLoadingFeed.collectAsState()
    val unavailableNoteIds by unavailableNoteIdsState
    var expandedNoteId by expandedNote
    var zapNoteId by sheets::zapNoteId
    var showNoLightningAddress by sheets::showNoLightningAddress
    var deleteNoteId by sheets::deleteNoteId
    var reportNoteId by sheets::reportNoteId
    var blockNoteId by sheets::blockNoteId
    var emojiPickerNoteId by sheets::emojiPickerNoteId
    var broadcastNoteId by sheets::broadcastNoteId
    var trustWebAuthor by sheets::trustWebAuthor
    val density = LocalDensity.current
    val scope = rememberCoroutineScope()
    // The tap line (TapAnchor) is where a row's card starts: the content's
    // top plus the row's own top padding. The first post sits on it at rest,
    // and a tapped post glides to it.
    // Uncarded rows carry no top padding (postRow), so there is nothing to take back.
    val rowTop = if (com.nostrvault.ui.components.isUncarded) 0.dp else FeedRowGap
    val listTop = padding.calculateTopPadding() + TapAnchor.BELOW_TOOLBAR - rowTop
    val listBottom = padding.calculateBottomPadding() + 88.dp + meterLift
    var listTopInRoot by remember { mutableFloatStateOf(0f) }
    // The room under the last rows is only as tall as the open post needs to
    // reach the tap line, so no blank stretch is left to scroll into.
    val hasRoom by rememberUpdatedState(keepsTapRoom)
    LaunchedEffect(listState, threadLineAnchor) {
        snapshotFlow {
            // The end of a move is a change too: only then is the room trimmed.
            Triple(expandedNote.value, listState.layoutInfo, hasRoom()) to threadLineAnchor.isMoving
        }.collect { (now, _) ->
            val (open, info, room) = now
            if (open == null) return@collect
            // Item offsets count from the end of the top padding.
            val start = listTopInRoot + info.beforeContentPadding
            val lastRow = info.totalItemsCount - if (room) 2 else 1
            val last = info.visibleItemsInfo.lastOrNull { it.index == lastRow }
            threadLineAnchor.fitRoom(
                open,
                rowsEnd = last?.let { start + it.offset + it.size },
                listEnd = listTopInRoot + info.viewportSize.height - info.afterContentPadding,
            )
        }
    }
    // Rows regrouped during a tap's move go in when it has settled.
    val threadsHold = remember { MotionHold<List<FeedThread>>() }
    // The open post's pictures keep their boxes when its card is made again.
    val openBoxes = com.nostrvault.ui.components.rememberOpenPostBoxes { expandedNote.value }
    // A condensed line's quote opens the quoted note, as the expanded row's does.
    val quoteActions = remember(viewModel, onNoteClick, onArticleClick) {
        CondensedQuoteActions(
            onOpen = onNoteClick,
            onArticleClick = onArticleClick,
            onMissing = { id -> viewModel.fetchMissingQuotedNotes(listOf(id)) },
        )
    }
    LazyColumn(
        state = listState,
        contentPadding = PaddingValues(top = listTop, bottom = listBottom),
        modifier = Modifier
            .fillMaxSize()
            .onGloballyPositioned {
                threadLineAnchor.viewportTop = it.positionInRoot().y + with(density) { (listTop + rowTop).toPx() }
                listTopInRoot = it.positionInRoot().y
            },
    ) {
        if (isThreaded) {
            // A card with replies under it is a different shape from a lone post,
            // so a recycled slot is only reused for its own shape.
            val threads = threadsHold.show(feedThreads) { threadLineAnchor.isMoving }
            items(threads, key = { it.rootId }, contentType = { if (it.entries.size > 1) "thread" else "single" }) { thread ->
                // A lone bare repost of a post your mute list hides: no card
                // (it was judged on empty text; only the original can tell).
                val loneRepost = thread.root?.takeIf { thread.entries.size == 1 && it.isBareRepost }
                if (loneRepost != null &&
                    rememberBareRepostDisplay(loneRepost, viewModel).second == RepostPlaceholder.MUTED
                ) return@items
                FeedThreadCard(
                    thread = thread,
                    profileFor = { pubkey -> allProfiles[pubkey] },
                    profiles = allProfiles,
                    openNoteId = expandedNoteId,
                    onOpenNoteChange = { id -> expandedNoteId = id },
                    isExpanded = threadFolds[thread.rootId] ?: false,
                    onExpandedChange = { expanded ->
                        threadFolds[thread.rootId] = expanded
                        if (!expanded) {
                            // iOS #3863: a fold closes the note it hides, and Show fewer
                            // (at a tall card's bottom) brings the card's top back on screen.
                            expandedNoteId = thread.openAfterFold(expandedNoteId, COLLAPSED_REPLY_LIMIT)
                            val card = listState.layoutInfo.visibleItemsInfo.firstOrNull { it.key == thread.rootId }
                            if (card != null && card.offset < 0) scope.launch { listState.animateScrollToItem(card.index) }
                        }
                    },
                    onProfileClick = openProfile,
                    avatarMenu = feedAvatarMenu,
                    onTrustWeb = { author -> trustWebAuthor = author },
                    onOpenThread = { note -> onNoteClick(note.id) },
                    onFetchMissingNote = viewModel::fetchMissingNote,
                    rootUnavailable = thread.rootId in unavailableNoteIds,
                    lineAnchor = threadLineAnchor,
                    bareRepostDisplay = { note -> rememberBareRepostDisplay(note, viewModel) },
                    quotesFor = { note -> rememberCondensedQuotes(note, viewModel.quotedNotesCache, viewModel::quotedNoteFor) },
                    quoteActions = quoteActions,
                    // iOS: 12pt sides in threaded mode, 12pt between rows.
                    modifier = Modifier.postRow(horizontal = 12.dp, vertical = FeedRowGap),
                    expandedRow = { note, _ -> openBoxes.Hold(note.id, expandedNoteId) {
                        FeedFullNoteRow(
                            note = note,
                            viewModel = viewModel,
                            allProfiles = allProfiles,
                            onNoteClick = onNoteClick,
                            onArticleClick = onArticleClick,
                            onProfileClick = openProfile,
                            onReply = onReply ?: { _ -> onCompose() },
                            onQuote = onQuote ?: {},
                            onZap = viewModel::quickZap,
                            onLongPressZap = { id -> zapNoteId = id },
                            onNoLightningAddress = { showNoLightningAddress = true },
                            onBroadcast = { id -> broadcastNoteId = id },
                            onTrustWeb = { author -> trustWebAuthor = author },
                            onReport = { id -> reportNoteId = id },
                            onBlock = { id -> blockNoteId = id },
                            onDelete = { id -> deleteNoteId = id },
                            onLongPressLike = { id -> emojiPickerNoteId = id },
                            // The line it answers sits right above it in the card.
                            showReplyContext = false,
                            // The thread card draws the one outline.
                            suppressCardStyling = true,
                            insideCard = true,
                        )
                    } },
                )
            }
        } else {
        items(items = notes, key = { it.id }, contentType = { feedRowContentType(it) }) { note ->
            FeedFullNoteRow(
                note = note,
                viewModel = viewModel,
                allProfiles = allProfiles,
                onNoteClick = onNoteClick,
                onArticleClick = onArticleClick,
                onProfileClick = openProfile,
                onReply = onReply ?: { _ -> onCompose() },
                onQuote = onQuote ?: {},
                onZap = viewModel::quickZap,
                onLongPressZap = { id -> zapNoteId = id },
                onNoLightningAddress = { showNoLightningAddress = true },
                onBroadcast = { id -> broadcastNoteId = id },
                onTrustWeb = { author -> trustWebAuthor = author },
                onReport = { id -> reportNoteId = id },
                onBlock = { id -> blockNoteId = id },
                onDelete = { id -> deleteNoteId = id },
                onLongPressLike = { id -> emojiPickerNoteId = id },
                // iOS: 16pt sides, 12pt between rows.
                modifier = Modifier.postRow(horizontal = 16.dp, vertical = FeedRowGap),
            )
        }
        }

        if (isLoadingMore) {
            item(contentType = "loading") {
                // iOS: a small spinner and "Loading..." in monospace.
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.Center,
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(vertical = 12.dp),
                ) {
                    CircularProgressIndicator(
                        color = LocalNostrVaultColors.current.primary,
                        strokeWidth = 2.dp,
                        modifier = Modifier.size(16.dp),
                    )
                    Spacer(Modifier.width(8.dp))
                    Text(
                        text = "Loading...",
                        color = SecondaryText,
                        fontSize = 12.sp,
                        fontWeight = FontWeight.SemiBold,
                        fontFamily = FontFamily.Monospace,
                    )
                }
            }
        }

        // Popular, Catch Up and Underrated are fixed sets: say the list
        // ended rather than stop on the background (iOS LocalDvmEndOfListFooter).
        if (com.nostrvault.service.LocalDvmFeeds.showsEndOfList(feedMode, hasNotes = notes.isNotEmpty(),
                isLoading = isLoadingFeed || isLoadingMore, hasMore = viewModel.dvmHasMore())) {
            item(key = "dvm_end_of_list", contentType = "dvm_end_of_list") {
                LocalDvmEndOfListFooter(feedMode)
            }
        }

        // While a post is open, room under the last rows so they can reach
        // the tap line too, until the reader scrolls back up past it. After the loading row, so the end of
        // the feed never shows a screen of blank before "Loading...".
        if (keepsTapRoom()) {
            item(key = TAP_ROOM_KEY, contentType = TAP_ROOM_KEY) {
                Spacer(Modifier.height(with(density) { threadLineAnchor.room.toDp() }))
            }
        }
    }
}

/** Space above and below each feed row (iOS: 12 pt between rows). */
private val FeedRowGap = 6.dp

private const val TAP_ROOM_KEY = "tap_line_room"

/** Row shape for LazyColumn slot reuse: reposts, posts with media and plain posts lay out differently. */
internal fun feedRowContentType(note: com.nostrvault.data.model.FeedNote): String = when {
    note.kind == 6 || note.kind == 16 -> "repost"
    note.mediaURLs.isNotEmpty() -> "media"
    else -> "note"
}

/**
 * The end of a Popular, Catch Up or Underrated list: the set is fixed, so the
 * list stopping is its end, not a stall. Says so, and how to get a new one.
 * iOS LocalDvmEndOfListFooter (iPhone wording).
 */
@Composable
internal fun LocalDvmEndOfListFooter(mode: com.nostrvault.data.model.FeedMode) {
    val text = com.nostrvault.service.LocalDvmFeeds.endOfListStatus(mode) ?: return
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 32.dp, vertical = 28.dp)
            .testTag("feed.endOfList"),
    ) {
        Box(
            Modifier
                .size(width = 36.dp, height = 3.dp)
                .background(SecondaryText.copy(alpha = 0.3f), androidx.compose.foundation.shape.CircleShape),
        )
        Spacer(Modifier.height(10.dp))
        Text(
            text = text,
            color = SecondaryText,
            fontSize = 13.sp,
            textAlign = androidx.compose.ui.text.style.TextAlign.Center,
        )
    }
}
