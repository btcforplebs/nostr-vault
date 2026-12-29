package com.nostrvault.ui.screens.feed.relays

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
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.FeedNote
import com.nostrvault.ui.screens.HashtagNote
import com.nostrvault.ui.screens.HashtagOlderSpinner
import com.nostrvault.ui.screens.groups.RelayFeedVisitBar
import androidx.compose.material.icons.filled.ArrowDropDown
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.OnAccent
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText

/**
 * The Relays feed's content (plan §2a): posts from the picked relays, newest
 * first. Nothing picked: "Pick relays to read" (the picker also opens by
 * itself once). Picked but nothing came: "No posts from these relays yet".
 * iOS `RelaysFeedView`.
 */
@Composable
internal fun RelaysFeed(
    viewModel: RelaysFeedViewModel,
    listState: LazyListState,
    contentPadding: PaddingValues,
    onNoteClick: (String) -> Unit,
    onArticleClick: (String) -> Unit,
    onProfileClick: (String) -> Unit,
    onReply: (String) -> Unit,
    onQuote: (String) -> Unit,
) {
    val selected by viewModel.selected.collectAsState()
    val status by viewModel.status.collectAsState()
    val showsEveryone by viewModel.showsEveryone.collectAsState()
    val notes by viewModel.notes.collectAsState()
    val isLoading by viewModel.isLoading.collectAsState()
    val loadingOlder by viewModel.loadingOlder.collectAsState()
    val profiles by viewModel.profiles.collectAsState()
    val quoted by viewModel.quoted.collectAsState()
    val likedIds by viewModel.likedEventIds.collectAsState()
    val repostedIds by viewModel.repostedEventIds.collectAsState()
    val visit by viewModel.visit.collectAsState()
    val colors = LocalNostrVaultColors.current

    // The sockets are open only while this feed shows.
    DisposableEffect(viewModel) {
        viewModel.setActive(true)
        onDispose { viewModel.setActive(false) }
    }
    // Quoted notes, asked of the picked relays only.
    LaunchedEffect(notes) {
        val ids = notes.flatMap { it.quotedEventIds }.distinct()
        if (ids.isNotEmpty()) viewModel.fetchQuoted(ids)
    }

    val byId = remember(notes) { notes.associateBy { it.id } }
    // Rows are not in the feed's note list; thread and compose screens look them up there.
    val cache: (String) -> Unit = { id -> byId[id]?.let(viewModel::cacheNote) }
    val openNote: (String) -> Unit = { id -> cache(id); onNoteClick(id) }
    val reply: (String) -> Unit = { id -> cache(id); onReply(id) }
    val quote: (String) -> Unit = { id -> cache(id); onQuote(id) }

    LazyColumn(
        state = listState,
        contentPadding = PaddingValues(
            top = contentPadding.calculateTopPadding(),
            bottom = contentPadding.calculateBottomPadding() + 88.dp,
        ),
        modifier = Modifier.fillMaxSize(),
    ) {
        visit?.let { item(key = "relays-visit") { RelayFeedVisitBar(it, viewModel::endVisit) } }
        when {
            selected.isEmpty() -> item(key = "relays-none") {
                RelaysEmpty(
                    title = "Pick relays to read",
                    detail = "Choose up to 10 relays. This feed shows posts from only those relays.",
                    onChoose = viewModel::openPicker,
                    onRetry = null,
                )
            }
            notes.isEmpty() && isLoading -> item(key = "relays-loading") {
                Box(Modifier.fillMaxWidth().padding(top = 60.dp), contentAlignment = Alignment.Center) {
                    CircularProgressIndicator(color = colors.primary)
                }
            }
            notes.isEmpty() -> item(key = "relays-empty") {
                // Say why, as Apple does (UX pass 2026-12-09): every picked relay failed, or nothing trusted came back.
                val failed = selected.count { status[it]?.label != null }
                RelaysEmpty(
                    title = "No posts from these relays yet",
                    detail = when {
                        failed > 0 && failed == selected.size -> "None of the picked relays answered. Check them in Choose relays."
                        showsEveryone -> "Nothing came back from them."
                        else -> "Nothing from people in your Web of Trust came back from them."
                    },
                    onChoose = viewModel::openPicker,
                    onRetry = viewModel::reload,
                )
            }
        }
        items(notes, key = { it.id }) { note: FeedNote ->
            LaunchedEffect(note.id) { viewModel.rowAppeared(note.id) }
            HashtagNote(note, quoted, profiles, likedIds, repostedIds, viewModel,
                openNote, onArticleClick, onProfileClick, reply, quote)
        }
        if (loadingOlder) item(key = "relays-older") { HashtagOlderSpinner() }
    }

    val showPicker by viewModel.showPicker.collectAsState()
    if (showPicker) {
        val entry by viewModel.entry.collectAsState()
        val listed by viewModel.listed.collectAsState()
        RelayPickerSheet(entry, listed, status, onDone = viewModel::save, onCancel = viewModel::closePicker)
    }
}

/**
 * The top bar's chip for this feed, where Following / Global sits on others
 * (plan §2a): "relay.primal.net", "3 relays" or "Choose relays". Opens the
 * picker. Beside it, the same trust shield Global has (Logen Q2).
 */
@Composable
internal fun RelaysChip(viewModel: RelaysFeedViewModel) {
    val selected by viewModel.selected.collectAsState()
    val colors = LocalNostrVaultColors.current
    val label = com.nostrvault.data.local.RelaysFeedRelays.chipLabel(selected)
    androidx.compose.material3.TextButton(
        onClick = viewModel::openPicker,
        modifier = Modifier.heightIn(min = 48.dp).clearAndSetSemantics {
            contentDescription = "Relays: $label"
            role = Role.Button
            onClick(label = "Choose which relays this feed reads") { viewModel.openPicker(); true }
        },
    ) {
        Icon(NostrVaultIcons.Relay, contentDescription = null, tint = colors.primary, modifier = Modifier.size(16.dp))
        Spacer(Modifier.size(6.dp))
        Text(label, color = colors.primary, fontSize = 14.sp, maxLines = 1)
        Icon(androidx.compose.material.icons.Icons.Filled.ArrowDropDown, contentDescription = null, tint = colors.primary, modifier = Modifier.size(18.dp))
    }
}

@Composable
private fun RelaysEmpty(title: String, detail: String?, onChoose: () -> Unit, onRetry: (() -> Unit)?) {
    val colors = LocalNostrVaultColors.current
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        modifier = Modifier
            .fillMaxWidth()
            .padding(top = 60.dp, start = 32.dp, end = 32.dp),
    ) {
        Icon(NostrVaultIcons.Relay, contentDescription = null, tint = SecondaryText, modifier = Modifier.size(28.dp))
        Spacer(Modifier.height(10.dp))
        Text(title, color = PrimaryText, fontSize = 17.sp, textAlign = TextAlign.Center)
        detail?.let {
            Spacer(Modifier.height(6.dp))
            Text(it, color = SecondaryText, fontSize = 13.sp, textAlign = TextAlign.Center)
        }
        Spacer(Modifier.height(16.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Button(
                onClick = onChoose,
                colors = ButtonDefaults.buttonColors(containerColor = colors.primary),
                modifier = Modifier.heightIn(min = 48.dp),
            ) { Text("Choose relays", color = OnAccent) }
            onRetry?.let {
                OutlinedButton(onClick = it, modifier = Modifier.heightIn(min = 48.dp)) { Text("Retry", color = colors.primary) }
            }
        }
    }
}
