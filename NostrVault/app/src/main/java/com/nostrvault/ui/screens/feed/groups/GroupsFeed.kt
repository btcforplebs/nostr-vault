package com.nostrvault.ui.screens.feed.groups

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.grid.LazyGridState
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.zIndex
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.groups.GroupsFeedTab
import com.nostrvault.service.groups.GroupsFeedReader.Phase
import com.nostrvault.service.groups.GroupsFeedReader.State
import com.nostrvault.ui.components.FoldBlocked
import com.nostrvault.ui.components.SkeletonFeed
import com.nostrvault.ui.components.newPostsFold
import com.nostrvault.ui.navigation.RelayChatsVisit
import com.nostrvault.ui.navigation.Screen
import com.nostrvault.ui.screens.HashtagNote
import com.nostrvault.ui.screens.HashtagOlderSpinner
import com.nostrvault.ui.screens.feed.LoadMoreEffect
import com.nostrvault.ui.screens.feed.MediaFeedGrid
import com.nostrvault.ui.screens.feed.NewPostsPill
import com.nostrvault.ui.screens.groups.GroupRelayLiveCard
import com.nostrvault.ui.screens.groups.GroupRelayViewModel
import com.nostrvault.ui.screens.groups.GroupWebFoldViewModel
import com.nostrvault.ui.screens.groups.rememberGroupPageWeb
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.Motion
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.OnAccent
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import kotlinx.coroutines.launch

/**
 * The Groups feed: one group relay's own notes, pictures, live video and voice
 * rooms, under a row of what it has. Saved posts show first; loading rows stand
 * in only when there are none. Everything here arrives sorted and filtered.
 * Apple twin: GroupsFeedView.swift.
 */
@Composable
internal fun GroupsFeed(
    viewModel: GroupsFeedViewModel,
    contentPadding: PaddingValues,
    everyone: Boolean,
    onToggleTrustScope: () -> Unit,
    onOpenGroups: (String) -> Unit,
    onNoteClick: (String) -> Unit,
    onArticleClick: (String) -> Unit,
    onProfileClick: (String) -> Unit,
    onReply: (String) -> Unit,
    onQuote: (String) -> Unit,
) {
    val page by viewModel.page.collectAsState()
    val posts by viewModel.posts.collectAsState()
    val spot = page.spot
    val address = page.address.orEmpty()
    val showsMedia = spot.shows(GroupsFeedTab.MEDIA)
    val showsNotes = spot.feed != null || spot.shows(GroupsFeedTab.NOTES)
    // One place in the list per relay and feed; another one starts at its top.
    val listState = rememberSaveable(address, spot.tab, saver = LazyListState.Saver) { LazyListState() }
    val gridState = rememberSaveable(address, saver = LazyGridState.Saver) { LazyGridState() }
    // Between picking a relay and its posts, never the last one's.
    val here = posts.takeIf { it.address == address }
    val scope = rememberCoroutineScope()

    // The connection is open only while this feed shows.
    DisposableEffect(viewModel) {
        viewModel.show(true)
        onDispose { viewModel.show(false) }
    }
    LaunchedEffect(showsMedia) { viewModel.showsMedia(showsMedia) }
    LaunchedEffect(address, spot) { if (spot.shows(GroupsFeedTab.LIVE)) viewModel.recheckLive() }
    // Only the list of notes holds new posts back.
    val atTop by remember(listState, showsNotes) { derivedStateOf { !showsNotes || listState.firstVisibleItemIndex == 0 } }
    LaunchedEffect(atTop) { viewModel.isAtTop(atTop) }
    val toTop by rememberUpdatedState<suspend () -> Unit> {
        val grid = showsMedia && here?.media?.isNotEmpty() == true
        val there = if (grid) gridState.firstVisibleItemIndex == 0 && gridState.firstVisibleItemScrollOffset == 0
        else listState.firstVisibleItemIndex == 0 && listState.firstVisibleItemScrollOffset == 0
        when {
            there -> viewModel.reload()
            grid -> Motion.toTop(gridState)
            else -> { viewModel.showWaiting(); Motion.toTop(listState) }
        }
    }
    LaunchedEffect(viewModel) { viewModel.toTop.collect { toTop() } }

    val row: @Composable () -> Unit = { GroupsFeedRow(page, everyone, viewModel::open, onToggleTrustScope, onOpenGroups) }
    if (page.relay != null && showsMedia && here?.media?.isNotEmpty() == true) {
        LaunchedEffect(here.media) { viewModel.fetchProfiles(here.media.map { it.pubkey }.distinct()) }
        MediaFeedGrid(
            notes = here.media, scopeFollowing = false, isRefreshing = false, isLoadingMore = here.loadingOlder,
            contentPadding = contentPadding,
            onNoteClick = { id -> here.media.firstOrNull { it.id == id }?.let(viewModel::cacheNote); onNoteClick(id) },
            onLoadMore = viewModel::older, gridState = gridState, header = row,
        )
        return
    }

    val near by remember(listState) {
        derivedStateOf { listState.layoutInfo.let { (it.visibleItemsInfo.lastOrNull()?.index ?: 0) >= it.totalItemsCount - 6 } }
    }
    // A page with nothing to show doesn't ask again: the reader itself looks a few pages further.
    LoadMoreEffect(near && showsNotes, here?.loadingOlder == true, here?.notes?.size ?: 0, viewModel::older)

    val actions = NoteOpeners(viewModel, onNoteClick, onArticleClick, onProfileClick, onReply, onQuote)
    val profiles by viewModel.profiles.collectAsState()
    val liked by viewModel.likedEventIds.collectAsState()
    val reposted by viewModel.repostedEventIds.collectAsState()
    val streams by viewModel.streams.collectAsState()
    val web = rememberGroupPageWeb(hiltViewModel<GroupWebFoldViewModel>())
    val cards = hiltViewModel<GroupRelayViewModel>()

    Box(Modifier.fillMaxSize()) {
        LazyColumn(
            state = listState,
            contentPadding = PaddingValues(top = contentPadding.calculateTopPadding(), bottom = contentPadding.calculateBottomPadding() + 88.dp),
            modifier = Modifier.fillMaxSize(),
        ) {
            when {
                page.relay == null && page.isKnown -> message(
                    NostrVaultIcons.Groups, "No groups yet",
                    "Join a group, and what its relay has shows here: notes, pictures, live video and voice rooms.", "Join or add a relay",
                ) { onOpenGroups(Screen.GroupJoin.createRoute()) }
                page.relay == null -> loading()
                else -> {
                    item(key = "row", contentType = "row") { row() }
                    when {
                        spot.shows(GroupsFeedTab.VOICE) -> item(key = "voice", contentType = "voice") {
                            GroupsFeedVoice(page.rooms, viewModel.canSign, profiles, web, onProfileClick, { onOpenGroups(Screen.GroupVoiceRoom.createRoute(it)) })
                        }
                        here?.phase == Phase.NEVER_CONNECT -> message(
                            NostrVaultIcons.Relay, "This relay is on Never Connect",
                            "Nothing is read from it. Take it off the list in Settings, under Relays, to see its posts.",
                        )
                        spot.shows(GroupsFeedTab.LIVE) -> {
                            val live = streams.takeIf { it.relay == page.relay?.url }?.live.orEmpty()
                            items(live, key = { "live-${it.authorPubkey}-${it.identifier}" }, contentType = { "live" }) { stream ->
                                Box(Modifier.padding(start = 16.dp, end = 16.dp, bottom = 14.dp)) { GroupRelayLiveCard(stream, profiles, web, cards) }
                            }
                            item(key = "live-note", contentType = "live-note") { LiveNote(live.isEmpty()) }
                        }
                        here == null -> loading()
                        here.phase == Phase.CHATS_ONLY -> message(
                            NostrVaultIcons.Chat, "Only group chats here", "This relay keeps no other posts. Its chats are in Messages.", "Open its chats",
                        ) { page.relay?.let { RelayChatsVisit.open(it.url) } }
                        !showsNotes || here.notes.isEmpty() -> empty(here, showsMedia, viewModel::reload)
                        else -> {
                            items(here.notes, key = { it.id }, contentType = { "note" }) { note ->
                                LaunchedEffect(note.id) {
                                    viewModel.fetchProfiles(listOf(note.pubkey))
                                    if (note.quotedEventIds.isNotEmpty()) viewModel.lookUp(note.quotedEventIds)
                                }
                                HashtagNote(
                                    note, here.quoted, profiles, liked, reposted, viewModel,
                                    onNoteClick = { actions.open(note, here, it) }, onArticleClick = actions.onArticleClick,
                                    onProfileClick = actions.onProfileClick, onReply = { actions.reply(note, it) }, onQuote = { actions.quote(note, it) },
                                )
                            }
                            if (here.loadingOlder) item(key = "older", contentType = "older") { HashtagOlderSpinner() }
                        }
                    }
                }
            }
        }
        val waiting = here?.waiting ?: 0
        if (showsNotes && waiting > 0) FoldBlocked(
            whenFolded = true,
            modifier = Modifier.align(Alignment.TopCenter).padding(top = contentPadding.calculateTopPadding() + 12.dp).zIndex(1f).newPostsFold(),
        ) {
            NewPostsPill(count = waiting, onClick = { viewModel.showWaiting(); scope.launch { Motion.toTop(listState) } })
        }
    }
}

/** The rows are not in the feed's note list; the screens they open look them up there. */
private class NoteOpeners(
    private val viewModel: GroupsFeedViewModel,
    private val onNoteClick: (String) -> Unit,
    val onArticleClick: (String) -> Unit,
    val onProfileClick: (String) -> Unit,
    private val onReply: (String) -> Unit,
    private val onQuote: (String) -> Unit,
) {
    /** [id]: the row's own note, or one it quotes. */
    fun open(note: FeedNote, posts: State, id: String) {
        viewModel.cacheNote(if (id == note.id) note else posts.quoted[id] ?: note)
        onNoteClick(id)
    }
    fun reply(note: FeedNote, id: String) { viewModel.cacheNote(note); onReply(id) }
    fun quote(note: FeedNote, id: String) { viewModel.cacheNote(note); onQuote(id) }
}

private fun LazyListScope.loading() = item(key = "loading", contentType = "loading") {
    SkeletonFeed(modifier = Modifier.clearAndSetSemantics { contentDescription = "Loading" })
}

/** Nothing to list says why. */
private fun LazyListScope.empty(posts: State, media: Boolean, onRetry: () -> Unit) {
    val title = if (media) "No pictures yet" else "No posts yet"
    val why = when (posts.phase) {
        Phase.NO_ANSWER -> "It isn't answering right now. The app keeps trying."
        Phase.MEMBERS_ONLY -> "It only shows its posts to its members."
        Phase.REFUSED -> "The relay didn't want to share its posts."
        else -> null
    }
    when {
        why != null -> message(NostrVaultIcons.Relay, "Couldn't load this relay", why, "Try again", onRetry)
        posts.phase == Phase.LOADING || posts.loadingOlder -> loading()
        posts.onlyHidden -> message(
            NostrVaultIcons.TrustShield, title, "This relay has posts, but none from people in your Web of Trust. The ··· menu can show everyone.",
        )
        else -> message(NostrVaultIcons.Groups, title, "Nothing on this relay so far. New posts show here as they come in.")
    }
}

/** A feed with nothing to list says why, and what to do about it. */
private fun LazyListScope.message(icon: ImageVector, title: String, text: String, button: String? = null, onClick: () -> Unit = {}) =
    item(key = "message", contentType = "message") {
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(12.dp),
            modifier = Modifier.fillMaxWidth().padding(horizontal = 40.dp, vertical = 60.dp),
        ) {
            Icon(icon, contentDescription = null, tint = SecondaryText, modifier = Modifier.size(38.dp))
            Text(title, color = PrimaryText, fontSize = 17.sp, fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center)
            Text(text, color = SecondaryText, fontSize = 14.sp, textAlign = TextAlign.Center)
            if (button != null) Button(
                onClick = onClick,
                colors = ButtonDefaults.buttonColors(containerColor = LocalNostrVaultColors.current.primary),
                modifier = Modifier.heightIn(min = 48.dp),
            ) { Text(button, color = OnAccent) }
        }
    }

@Composable
private fun LiveNote(nobody: Boolean) = Text(
    if (nobody) "Nobody is live right now. When a member goes live on this relay, it shows here."
    else "When a member goes live on this relay, it shows here.",
    color = SecondaryText, fontSize = 13.sp, textAlign = TextAlign.Center,
    modifier = Modifier.fillMaxWidth().padding(horizontal = 48.dp, vertical = if (nobody) 60.dp else 4.dp),
)
