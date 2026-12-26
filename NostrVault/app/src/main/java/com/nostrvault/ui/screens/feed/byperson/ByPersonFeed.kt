package com.nostrvault.ui.screens.feed.byperson

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.material.icons.filled.RecentActors
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.ui.components.AvatarImage
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.OnAccent
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText

/**
 * The By person feed: one row per person you follow who posted this week (avatar,
 * name, new count, a line of their latest), newest activity first. Tap a
 * row for just their notes (threaded when Following is, ByPersonThreads);
 * Back returns to the list. iOS `ByPersonView`.
 */
@Composable
internal fun ByPersonFeed(
    viewModel: ByPersonViewModel,
    /** Following's model and sheets: notes here get its row and every action (ByPersonNoteRow). */
    feed: com.nostrvault.ui.screens.feed.FeedViewModel,
    sheets: com.nostrvault.ui.screens.feed.FeedSheetState,
    contentPadding: PaddingValues,
    onNoteClick: (String) -> Unit,
    onArticleClick: (String) -> Unit,
    onProfileClick: (String) -> Unit,
    onReply: (String) -> Unit,
    onQuote: (String) -> Unit,
) {
    DisposableEffect(viewModel) {
        viewModel.setActive(true)
        onDispose { viewModel.setActive(false) }
    }
    val person by viewModel.person.collectAsState()
    val profiles by viewModel.profiles.collectAsState()
    val padding = PaddingValues(
        top = contentPadding.calculateTopPadding(),
        bottom = contentPadding.calculateBottomPadding() + 88.dp,
    )
    // Held above the swap, so Back (button or system gesture) returns to the
    // list where it was, not to the top (iOS ByPersonScroll).
    val peopleListState = rememberLazyListState()
    val who = person
    if (who == null) {
        PeopleList(viewModel, peopleListState, padding, profiles)
    } else {
        BackHandler { viewModel.close() }
        PersonNotes(viewModel, feed, sheets, who, padding, profiles, onNoteClick, onArticleClick, onProfileClick, onReply, onQuote)
    }
}

@Composable
private fun PeopleList(
    viewModel: ByPersonViewModel,
    listState: LazyListState,
    padding: PaddingValues,
    profiles: Map<String, FeedProfile>,
) {
    val rows by viewModel.rows.collectAsState()
    val isLoading by viewModel.isLoading.collectAsState()
    val colors = LocalNostrVaultColors.current
    LazyColumn(state = listState, contentPadding = padding, modifier = Modifier.fillMaxSize()) {
        when {
            rows.isEmpty() && isLoading -> item(key = "byperson-loading") {
                Box(Modifier.fillMaxWidth().padding(top = 60.dp), contentAlignment = Alignment.Center) {
                    CircularProgressIndicator(color = colors.primary)
                }
            }
            rows.isEmpty() -> item(key = "byperson-empty") {
                Column(
                    horizontalAlignment = Alignment.CenterHorizontally,
                    modifier = Modifier.fillMaxWidth().padding(top = 60.dp, start = 32.dp, end = 32.dp),
                ) {
                    Icon(androidx.compose.material.icons.Icons.Filled.RecentActors, contentDescription = null, tint = SecondaryText, modifier = Modifier.size(28.dp))
                    Spacer(Modifier.height(10.dp))
                    Text("No posts from people you follow yet", color = PrimaryText, fontSize = 17.sp, textAlign = TextAlign.Center)
                    Spacer(Modifier.height(6.dp))
                    Text(
                        "People show here once their posts reach your Following feed.",
                        color = SecondaryText, fontSize = 13.sp, textAlign = TextAlign.Center,
                    )
                }
            }
        }
        items(rows, key = { it.pubkey }) { row ->
            PersonRow(row, profiles[row.pubkey], onClick = { viewModel.open(row.pubkey) })
        }
    }
}

@Composable
private fun PersonRow(row: ByPersonRules.Row, profile: FeedProfile?, onClick: () -> Unit) {
    val colors = LocalNostrVaultColors.current
    val name = profile?.bestName ?: com.nostrvault.ui.screens.profile.shortNpub(row.pubkey)
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 64.dp)
            .clickable(onClickLabel = "Show their notes", onClick = onClick)
            .clearAndSetSemantics {
                contentDescription = (if (row.newCount > 0) "$name, ${row.newCount} new. " else "$name. ") +
                    ByPersonRules.preview(row.latest)
                role = Role.Button
            }
            .padding(horizontal = 16.dp, vertical = 10.dp),
    ) {
        AvatarImage(url = profile?.pictureURL, pubkey = row.pubkey, size = 44.dp, displayName = profile?.bestName)
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    // Read people stay listed, just not bold (Apple ByPersonView).
                    name, color = PrimaryText, fontSize = 16.sp,
                    fontWeight = if (row.newCount > 0) FontWeight.Bold else FontWeight.SemiBold,
                    maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false),
                )
                // The newest note's time, as Apple and web show it (UX pass 2026-12-09).
                Text(
                    " · " + com.nostrvault.ui.components.formatTimestamp(row.latest.createdAt.time / 1000),
                    color = SecondaryText, fontSize = 13.sp, maxLines = 1,
                )
            }
            Text(
                ByPersonRules.preview(row.latest),
                color = SecondaryText, fontSize = 14.sp, maxLines = 1, overflow = TextOverflow.Ellipsis,
            )
        }
        if (row.newCount > 0) {
            Spacer(Modifier.width(10.dp))
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .heightIn(min = 24.dp)
                    .background(colors.primary, RoundedCornerShape(12.dp))
                    .padding(horizontal = 8.dp, vertical = 2.dp),
            ) {
                Text(ByPersonRules.countLabel(row.newCount), color = OnAccent, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
            }
        }
    }
}

@Composable
private fun PersonNotes(
    viewModel: ByPersonViewModel,
    feed: com.nostrvault.ui.screens.feed.FeedViewModel,
    sheets: com.nostrvault.ui.screens.feed.FeedSheetState,
    pubkey: String,
    padding: PaddingValues,
    profiles: Map<String, FeedProfile>,
    onNoteClick: (String) -> Unit,
    onArticleClick: (String) -> Unit,
    onProfileClick: (String) -> Unit,
    onReply: (String) -> Unit,
    onQuote: (String) -> Unit,
) {
    val notes by viewModel.personNotes.collectAsState()
    val threaded by viewModel.threaded.collectAsState()
    val threads = rememberPersonThreads(viewModel, notes, threaded)
    // Thread card lines open in place first, as in Following.
    var openNoteId by remember(pubkey) { mutableStateOf<String?>(null) }
    // The open post's pictures keep their boxes when its card is made again.
    val openBoxes = com.nostrvault.ui.components.rememberOpenPostBoxes { openNoteId }
    val threadFolds = remember(pubkey) { mutableStateMapOf<String, Boolean>() }
    val colors = LocalNostrVaultColors.current
    val listState = rememberLazyListState()
    LaunchedEffect(notes) {
        val ids = notes.flatMap { it.quotedEventIds }.distinct()
        if (ids.isNotEmpty()) viewModel.fetchQuoted(ids)
    }
    val byId = remember(notes) { notes.associateBy { it.id } }
    val cache: (String) -> Unit = { id -> byId[id]?.let(viewModel::cacheNote) }
    val openNote: (String) -> Unit = { id -> cache(id); onNoteClick(id) }
    val reply: (String) -> Unit = { id -> cache(id); onReply(id) }
    val quote: (String) -> Unit = { id -> cache(id); onQuote(id) }
    val name = profiles[pubkey]?.bestName ?: com.nostrvault.ui.screens.profile.shortNpub(pubkey)
    LazyColumn(state = listState, contentPadding = padding, modifier = Modifier.fillMaxSize()) {
        item(key = "byperson-header") {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
                modifier = Modifier.fillMaxWidth().padding(horizontal = 4.dp, vertical = 4.dp),
            ) {
                // "‹ People" back and the person's avatar + name as the profile button, as on Apple and web.
                androidx.compose.material3.TextButton(onClick = viewModel::close, modifier = Modifier.heightIn(min = 48.dp)) {
                    Icon(NostrVaultIcons.Back, contentDescription = null, tint = colors.primary, modifier = Modifier.size(20.dp))
                    Text("People", color = colors.primary)
                }
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier
                        .weight(1f)
                        .heightIn(min = 48.dp)
                        .clickable(onClickLabel = "Open profile") { onProfileClick(pubkey) }
                        .clearAndSetSemantics { contentDescription = "Open $name's profile"; role = Role.Button },
                ) {
                    AvatarImage(url = profiles[pubkey]?.pictureURL, pubkey = pubkey, size = 28.dp, displayName = profiles[pubkey]?.bestName)
                    Spacer(Modifier.width(8.dp))
                    Text(
                        name, color = PrimaryText, fontSize = 17.sp, fontWeight = FontWeight.SemiBold,
                        maxLines = 1, overflow = TextOverflow.Ellipsis,
                    )
                }
            }
        }
        if (notes.isEmpty()) item(key = "byperson-notes-empty") {
            Text(
                "No notes from $name in your feed right now.",
                color = SecondaryText, fontSize = 14.sp, textAlign = TextAlign.Center,
                modifier = Modifier.fillMaxWidth().padding(top = 40.dp, start = 32.dp, end = 32.dp),
            )
        }
        if (threads != null) {
            items(threads, key = { "thread-${it.rootId}" }) { thread ->
                PersonThreadCard(
                    thread, viewModel, feed, sheets, profiles,
                    openNoteId = openNoteId,
                    openBoxes = openBoxes,
                    onOpenNoteChange = { openNoteId = it },
                    isExpanded = threadFolds[thread.rootId] ?: false,
                    onExpandedChange = { threadFolds[thread.rootId] = it },
                    onNoteClick = onNoteClick,
                    onArticleClick = onArticleClick,
                    onProfileClick = onProfileClick,
                    onReply = onReply,
                    onQuote = onQuote,
                )
            }
        } else {
            items(notes, key = { it.id }) { note ->
                ByPersonNoteRow(note, feed, sheets, profiles, openNote, onArticleClick, onProfileClick, reply, quote)
            }
        }
    }
}
