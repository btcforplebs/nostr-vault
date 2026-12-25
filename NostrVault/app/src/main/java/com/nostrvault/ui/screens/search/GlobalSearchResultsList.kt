package com.nostrvault.ui.screens

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material3.HorizontalDivider
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.SearchFilter
import com.nostrvault.ui.components.NoteCard
import com.nostrvault.ui.components.TrustWebDialog
import com.nostrvault.ui.components.postRow
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.SeparatorColor

/** Where a search result's taps go. [onPerson] is a Users row; avatars and names in notes use [onProfileClick]. */
internal class SearchResultActions(
    val onPerson: (String) -> Unit,
    val onNoteClick: (String) -> Unit,
    val onArticleClick: (String) -> Unit,
    val onProfileClick: (String) -> Unit,
    val onReply: (String) -> Unit,
    val onQuote: (String) -> Unit,
    /** Searches the Vault for the same words; null where there is no way there. */
    val onVaultSearch: ((String) -> Unit)? = null,
)

/**
 * One search result note: the feed's card with the search model's likes,
 * reposts and zaps. [onTrustWeb] opens a post's globe, [onZapTarget] the
 * amount sheet.
 */
@Composable
internal fun SearchNoteCard(
    note: FeedNote,
    viewModel: SearchViewModel,
    actions: SearchResultActions,
    onTrustWeb: (String) -> Unit,
    onZapTarget: (com.nostrvault.ui.components.NoteZapTarget) -> Unit,
) {
    val profiles by viewModel.profiles.collectAsState()
    val quotedNotesCache by viewModel.quotedNotesCache.collectAsState()
    val likedIds by viewModel.likedEventIds.collectAsState()
    val repostedIds by viewModel.repostedEventIds.collectAsState()
    val quotedNotesMap = remember(note.id, note.quotedEventIds, quotedNotesCache) {
        note.quotedEventIds.mapNotNull { qid ->
            viewModel.quotedNoteFor(qid)?.let { qid to it }
        }.toMap()
    }
    NoteCard(
        note = note,
        avatarMenu = viewModel.avatarMenu,
        profile = viewModel.profileFor(note.pubkey),
        profiles = profiles,
        quotedNotes = quotedNotesMap,
        isLiked = note.effectiveEventId in likedIds,
        isReposted = note.effectiveEventId in repostedIds,
        onNoteClick = actions.onNoteClick,
        onArticleClick = actions.onArticleClick,
        onProfileClick = actions.onProfileClick,
        onLike = viewModel::likeNote,
        onRepost = viewModel::repostNote,
        onReply = actions.onReply,
        onQuote = actions.onQuote,
        onZap = { viewModel.zapNote(note.effectiveEventId, note.effectiveAuthor) },
        onLongPressZap = { onZapTarget(com.nostrvault.ui.components.NoteZapTarget(note.effectiveEventId, note.effectiveAuthor)) },
        onTrustWeb = if (viewModel.isOwnNote(note.effectiveAuthor)) null else onTrustWeb,
        // Carded: a real card with the feed's gap; Uncarded: flat with the accent line.
        modifier = Modifier.postRow(horizontal = 16.dp, vertical = 6.dp),
    )
}

/**
 * A typed search's results: per-source chips, then Users, Notes, the
 * outside-your-web fold, Hashtags and Links, or the loading / nothing-found
 * state. Holds its own zap sheet and post globe. Shared by the Search tab and
 * the WoT page's search.
 */
@Composable
internal fun GlobalSearchResultsList(
    viewModel: SearchViewModel,
    actions: SearchResultActions,
    listState: LazyListState,
    topPadding: Dp,
    bottomPadding: Dp,
    modifier: Modifier = Modifier,
) {
    val query by viewModel.query.collectAsState()
    val page by viewModel.page.collectAsState()
    val fold by viewModel.fold.collectAsState()
    val isSearching by viewModel.isSearching.collectAsState()
    val resultFilter by viewModel.resultFilter.collectAsState()
    val searchFilter by viewModel.filter.collectAsState()
    val sources by viewModel.sources.collectAsState()
    val pendingNoteId by viewModel.pendingNoteId.collectAsState()
    val profiles by viewModel.profiles.collectAsState()
    val quotedNotesCache by viewModel.quotedNotesCache.collectAsState()
    val colors = LocalNostrVaultColors.current
    // The post bar's Web of Trust button: the author whose map is open.
    var trustWebAuthor by remember { mutableStateOf<String?>(null) }
    var zapTarget by remember { mutableStateOf<com.nostrvault.ui.components.NoteZapTarget?>(null) }

    // Rows on screen stay where they are while more arrive (SearchRowPlan).
    val rowsState = remember { SearchRowsState() }
    val rows = remember(page, fold, resultFilter) {
        Snapshot.withoutReadObservation {
            val lastOnScreen = listState.layoutInfo.visibleItemsInfo.lastOrNull()?.index ?: -1
            rowsState.update(page, resultFilter, fold.open, fold.tapped, lastOnScreen).also {
                // A new query's list starts at its top, not wherever the last one's first row went.
                if (rowsState.startedOver) listState.requestScrollToItem(0)
            }
        }
    }
    val outsideCount = SearchRowPlan.outsideCount(page, resultFilter)

    val noteCard: @Composable (FeedNote) -> Unit = { note ->
        SearchNoteCard(note, viewModel, actions, onTrustWeb = { trustWebAuthor = it }, onZapTarget = { zapTarget = it })
    }

    // Fetch embedded quoted notes (nostr:note1.../nevent1...) in search results
    // plus their authors' profiles, so they resolve instead of spinning forever.
    LaunchedEffect(page) {
        val quotedIds = page.inside.notes.flatMap { it.quotedEventIds }.distinct()
        if (quotedIds.isNotEmpty()) viewModel.fetchMissingQuotedNotes(quotedIds)
    }
    LaunchedEffect(page, quotedNotesCache) {
        val quotedIds = page.inside.notes.flatMap { it.quotedEventIds }.distinct()
        if (quotedIds.isNotEmpty()) viewModel.fetchMissingQuotedProfiles(quotedIds)
    }

    Column(
        modifier
            .fillMaxSize()
            .padding(top = topPadding),
    ) {
        // Per-source status stays above the results while they stream in.
        if (sources.isNotEmpty()) {
            SearchSourcesRow(sources = sources)
            HorizontalDivider(color = SeparatorColor, thickness = 0.5.dp)
        }
        val stateModifier = Modifier.weight(1f).padding(bottom = bottomPadding)
        if (page.isEmpty) {
            SearchNothingYet(
                query = query,
                isSearching = isSearching,
                lookingUpNote = pendingNoteId != null,
                showClearFilter = searchFilter.isActive && page.foundAnything,
                onClearFilter = { viewModel.setFilter(SearchFilter.ALL) },
                inYourVault = if (actions.onVaultSearch != null) page.inYourVault else 0,
                onVaultSearch = { actions.onVaultSearch?.invoke(query.trim()) },
                accent = colors.primary,
                modifier = stateModifier,
            )
        } else {
            LazyColumn(
                state = listState,
                contentPadding = PaddingValues(bottom = bottomPadding + 88.dp),
                modifier = Modifier.weight(1f).fillMaxWidth(),
            ) {
                itemsIndexed(rows, key = { _, row -> row.key }, contentType = { _, row -> row::class }) { i, row ->
                    // Rows of one kind sit 8 apart; the last of them leaves the gap to what follows.
                    val next = rows.getOrNull(i + 1)
                    val boxed = Modifier.searchSectionRow(last = next == null || next::class != row::class)
                    when (row) {
                        is SearchRow.Header -> SearchSectionHeader(row.title, first = i == 0)
                        SearchRow.Fold -> OutsideFoldLine(outsideCount, fold.open, viewModel::toggleOutside)
                        is SearchRow.Person -> SearchProfileRow(
                            profile = row.profile,
                            profiles = profiles,
                            onClick = { actions.onPerson(row.profile.pubkey) },
                            modifier = boxed,
                        )
                        is SearchRow.Note -> noteCard(row.note)
                        is SearchRow.Tag -> SearchHashtagRow(
                            tag = row.tag,
                            onClick = { viewModel.setQuery("#${row.tag}") },
                            colors = colors,
                            modifier = boxed,
                        )
                        is SearchRow.Link -> SearchLinkRow(link = row.link, colors = colors, modifier = boxed)
                    }
                }
                if (rows.isEmpty()) {
                    item(key = "empty-filter") { SearchEmptyTabState(resultFilter, query) }
                }
            }
        }
    }

    // Hold on a row's bolt: pick an amount (tap zaps the default, as in the feed).
    com.nostrvault.ui.components.NoteZapSheet(
        target = zapTarget,
        defaultAmount = viewModel.defaultZapSats,
        onDismiss = { zapTarget = null },
        onZap = { target, amount, comment ->
            zapTarget = null
            viewModel.zapNote(target.noteId, target.pubkey, amount, comment)
        },
    )

    trustWebAuthor?.let { author ->
        TrustWebDialog(
            author = author,
            initialPath = null,
            onProfileClick = actions.onProfileClick,
            onDismiss = { trustWebAuthor = null },
        )
    }
}
