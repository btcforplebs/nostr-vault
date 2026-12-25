package com.nostrvault.ui.screens

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material3.HorizontalDivider
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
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
    val results by viewModel.results.collectAsState()
    val outside by viewModel.outside.collectAsState()
    val showsOutside by viewModel.showsOutside.collectAsState()
    val isSearching by viewModel.isSearching.collectAsState()
    val resultFilter by viewModel.resultFilter.collectAsState()
    val searchFilter by viewModel.filter.collectAsState()
    val foundAnything by viewModel.foundAnything.collectAsState()
    val sources by viewModel.sources.collectAsState()
    val inYourVault by viewModel.inYourVault.collectAsState()
    val pendingNoteId by viewModel.pendingNoteId.collectAsState()
    val profiles by viewModel.profiles.collectAsState()
    val quotedNotesCache by viewModel.quotedNotesCache.collectAsState()
    val colors = LocalNostrVaultColors.current
    // The post bar's Web of Trust button: the author whose map is open.
    var trustWebAuthor by remember { mutableStateOf<String?>(null) }
    var zapTarget by remember { mutableStateOf<com.nostrvault.ui.components.NoteZapTarget?>(null) }

    // Hashtags and links are read out of the matching notes, as on the iPhone.
    val hashtagResults = remember(results.notes, query) { SearchResultSections.hashtags(results.notes, query) }
    val linkResults = remember(results.notes) { SearchResultSections.links(results.notes) }
    // People and notes from outside your web fold under one line; their hashtags and links stay out with them.
    val outsidePeople = if (SearchResultSections.shows(resultFilter, SearchResultFilter.USERS)) outside.profiles else emptyList()
    val outsideNotes = if (SearchResultSections.shows(resultFilter, SearchResultFilter.NOTES)) outside.notes else emptyList()
    val outsideBio = if (SearchResultSections.shows(resultFilter, SearchResultFilter.USERS)) outside.bioProfiles else emptyList()
    val showOutside = outsidePeople.isNotEmpty() || outsideNotes.isNotEmpty() || outsideBio.isNotEmpty()
    val anyResults = !results.isEmpty || !outside.isEmpty
    val showUsers = SearchResultSections.shows(resultFilter, SearchResultFilter.USERS) && results.profiles.isNotEmpty()
    val showNotes = SearchResultSections.shows(resultFilter, SearchResultFilter.NOTES) && results.notes.isNotEmpty()
    val showBio = SearchResultSections.shows(resultFilter, SearchResultFilter.USERS) && results.bioProfiles.isNotEmpty()
    val showHashtags = SearchResultSections.shows(resultFilter, SearchResultFilter.HASHTAGS) && hashtagResults.isNotEmpty()
    val showLinks = SearchResultSections.shows(resultFilter, SearchResultFilter.LINKS) && linkResults.isNotEmpty()

    val noteCard: @Composable (FeedNote) -> Unit = { note ->
        SearchNoteCard(note, viewModel, actions, onTrustWeb = { trustWebAuthor = it }, onZapTarget = { zapTarget = it })
    }

    // Fetch embedded quoted notes (nostr:note1.../nevent1...) in search results
    // plus their authors' profiles, so they resolve instead of spinning forever.
    LaunchedEffect(results) {
        val quotedIds = results.notes.flatMap { it.quotedEventIds }.distinct()
        if (quotedIds.isNotEmpty()) viewModel.fetchMissingQuotedNotes(quotedIds)
    }
    LaunchedEffect(results, quotedNotesCache) {
        val quotedIds = results.notes.flatMap { it.quotedEventIds }.distinct()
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
        if (!anyResults) {
            SearchNothingYet(
                query = query,
                isSearching = isSearching,
                lookingUpNote = pendingNoteId != null,
                showClearFilter = searchFilter.isActive && foundAnything,
                onClearFilter = { viewModel.setFilter(SearchFilter.ALL) },
                inYourVault = if (actions.onVaultSearch != null) inYourVault else 0,
                onVaultSearch = { actions.onVaultSearch?.invoke(query.trim()) },
                accent = colors.primary,
                modifier = stateModifier,
            )
        } else {
            val firstSection = when {
                showUsers -> SearchResultFilter.USERS
                showNotes -> SearchResultFilter.NOTES
                // Only bios matched: their header sits first, like Users'.
                showBio -> null
                showOutside -> SearchResultFilter.ALL
                showHashtags -> SearchResultFilter.HASHTAGS
                else -> SearchResultFilter.LINKS
            }
            LazyColumn(
                state = listState,
                contentPadding = PaddingValues(bottom = bottomPadding + 88.dp),
                modifier = Modifier.weight(1f).fillMaxWidth(),
            ) {
                // Every matching person, the way the iPhone lists them;
                // the Users tab is how to see only people.
                if (showUsers) {
                    item(key = "users-header") { SearchSectionHeader("Users", firstSection == SearchResultFilter.USERS) }
                    itemsIndexed(results.profiles, key = { _, it -> it.pubkey }) { i, profile ->
                        SearchProfileRow(
                            profile = profile,
                            profiles = profiles,
                            onClick = { actions.onPerson(profile.pubkey) },
                            modifier = Modifier.searchSectionRow(last = i == results.profiles.lastIndex),
                        )
                    }
                }
                if (showNotes) {
                    item(key = "notes-header") { SearchSectionHeader("Notes", firstSection == SearchResultFilter.NOTES) }
                    items(results.notes, key = { it.id }) { note -> noteCard(note) }
                }
                // Found by their bio, not their name: people, but not who was typed.
                if (showBio) {
                    item(key = "bio-header") { SearchSectionHeader(if (firstSection == null) "Users" else "More users", firstSection == null) }
                    itemsIndexed(results.bioProfiles, key = { _, it -> it.pubkey }) { i, profile ->
                        SearchProfileRow(
                            profile = profile,
                            profiles = profiles,
                            onClick = { actions.onPerson(profile.pubkey) },
                            modifier = Modifier.searchSectionRow(last = i == results.bioProfiles.lastIndex),
                        )
                    }
                }
                // Outside your web, after Notes as on iOS.
                searchOutsideFold(
                    people = outsidePeople,
                    notes = outsideNotes,
                    bioPeople = outsideBio,
                    open = showsOutside,
                    onToggle = viewModel::toggleOutside,
                    personRow = { profile, modifier ->
                        SearchProfileRow(
                            profile = profile,
                            profiles = profiles,
                            onClick = { actions.onPerson(profile.pubkey) },
                            modifier = modifier,
                        )
                    },
                    noteCard = noteCard,
                )
                // Hashtags written in the matching notes
                if (showHashtags) {
                    item(key = "hashtags-header") { SearchSectionHeader("Hashtags", firstSection == SearchResultFilter.HASHTAGS) }
                    itemsIndexed(hashtagResults, key = { _, it -> "tag-$it" }) { i, tag ->
                        SearchHashtagRow(
                            tag = tag,
                            onClick = { viewModel.setQuery("#$tag") },
                            colors = colors,
                            modifier = Modifier.searchSectionRow(last = i == hashtagResults.lastIndex),
                        )
                    }
                }
                // Links the matching notes contain
                if (showLinks) {
                    item(key = "links-header") { SearchSectionHeader("Links", firstSection == SearchResultFilter.LINKS) }
                    itemsIndexed(linkResults, key = { _, it -> "link-${it.url}" }) { i, link ->
                        SearchLinkRow(
                            link = link,
                            colors = colors,
                            modifier = Modifier.searchSectionRow(last = i == linkResults.lastIndex),
                        )
                    }
                }
                if (!showUsers && !showNotes && !showBio && !showHashtags && !showLinks && !showOutside) {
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
