package com.nostrvault.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.data.model.SearchFilter
import com.nostrvault.ui.navigation.LocalOpenHashtag
import com.nostrvault.ui.screens.GlobalSearchFilterRow
import com.nostrvault.ui.screens.GlobalSearchResultsList
import com.nostrvault.ui.screens.SearchFilterCaption
import com.nostrvault.ui.screens.SearchResultActions
import com.nostrvault.ui.screens.SearchViewModel
import com.nostrvault.ui.screens.recentSearchesSection
import com.nostrvault.ui.screens.trendingHashtagsSection
import com.nostrvault.ui.screens.vault.VaultSearchFrame
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.Surface0

/** Where the WoT page's search opens what it finds, besides people (they centre the globe). */
class WotSearchNav(
    val onNoteClick: (String) -> Unit,
    val onArticleClick: (String) -> Unit,
    val onReply: (String) -> Unit,
    val onQuote: (String) -> Unit,
    val onAddressClick: (String) -> Unit,
    /** Opens the Vault's search on what was typed here. */
    val onVaultSearch: (String) -> Unit,
)

/**
 * The WoT page's search: it opens and looks like the Vault's search (the bar
 * grows out of the magnifying glass, the results sit on the page under it,
 * [VaultSearchFrame]), but searches all of Nostr: the app's global search
 * (Users, Notes, Hashtags, Links; who/when filter; outside-your-web fold).
 * A Users row, or a pasted npub, centres the globe on that person through
 * [onPerson]. Before you type it shows recent searches and trending tags.
 *
 * The query lives in the search model, kept with the tab; [stillOpen] says
 * whether the page went away for good (then the query is cleared, as the
 * old people search cleared on close) or only for a tab switch. The bar's ✕
 * folds back into the icon, then [onClose] runs.
 */
@Composable
internal fun WotGlobalSearch(
    onPerson: (String) -> Unit,
    onProfileClick: (String) -> Unit,
    nav: WotSearchNav?,
    stillOpen: () -> Boolean,
    onClose: () -> Unit,
    bottomInset: Dp,
) {
    val viewModel: SearchViewModel = hiltViewModel()
    val query by viewModel.query.collectAsState()
    val recentSearches by viewModel.recentSearches.collectAsState()
    val trendingHashtags by viewModel.trendingHashtags.collectAsState()
    val searchFilter by viewModel.filter.collectAsState()
    val colors = LocalNostrVaultColors.current
    val openHashtag = LocalOpenHashtag.current
    val keyboard = LocalSoftwareKeyboardController.current
    val focusManager = LocalFocusManager.current
    val hideKeyboard = { keyboard?.hide(); focusManager.clearFocus() }
    val actions = SearchResultActions(
        onPerson = onPerson,
        onNoteClick = nav?.onNoteClick ?: {},
        onArticleClick = nav?.onArticleClick ?: {},
        onProfileClick = onProfileClick,
        onReply = nav?.onReply ?: {},
        onQuote = nav?.onQuote ?: {},
        onVaultSearch = nav?.onVaultSearch,
    )

    // Your own notes are in the Vault's search; this one is for everyone else.
    LaunchedEffect(viewModel) { viewModel.hideOwnNotes() }
    DisposableEffect(Unit) {
        onDispose { if (!stillOpen()) viewModel.clearSearch() }
    }
    // A pasted note or address opens it; a pasted npub centres the globe.
    LaunchedEffect(Unit) {
        viewModel.directLookup.collect { result ->
            when (result) {
                is SearchViewModel.DirectLookupResult.NavigateToNote -> actions.onNoteClick(result.noteId)
                is SearchViewModel.DirectLookupResult.NavigateToProfile -> onPerson(result.pubkey)
                is SearchViewModel.DirectLookupResult.NavigateToAddress -> nav?.onAddressClick?.invoke(result.naddr)
            }
        }
    }

    // The Vault's page: opaque over the globe, results down to the floating tab bar.
    VaultSearchFrame(
        text = query,
        // The bar's clear also puts the result type back on All, as the Search tab's does.
        onTextChange = { if (it.isEmpty()) viewModel.clearSearch() else viewModel.setQuery(it) },
        onSubmit = hideKeyboard,
        onClose = onClose,
        placeholder = "Search users, notes, hashtags...",
        modifier = Modifier.background(Surface0),
    ) {
        GlobalSearchFilterRow(viewModel, Modifier.padding(horizontal = 16.dp, vertical = 4.dp))
        SearchFilterCaption(filter = searchFilter, onClear = { viewModel.setFilter(SearchFilter.ALL) }, accent = colors.primary)
        if (query.length < 2) {
            val openTag = { tag: String -> if (openHashtag != null) openHashtag(tag) else viewModel.setQuery("#$tag") }
            if (recentSearches.isEmpty() && trendingHashtags.isEmpty()) {
                Text(
                    "Find people, notes, hashtags and links.",
                    color = SecondaryText,
                    fontSize = 14.sp,
                    modifier = Modifier.padding(16.dp),
                )
            } else {
                LazyColumn(
                    contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 8.dp, bottom = bottomInset + 16.dp),
                    modifier = Modifier.fillMaxSize(),
                ) {
                    recentSearchesSection(recentSearches, onPick = viewModel::setQuery, onClear = viewModel::clearRecentSearches)
                    trendingHashtagsSection(trendingHashtags, colors, onTag = openTag)
                }
            }
        } else {
            GlobalSearchResultsList(
                viewModel = viewModel,
                actions = actions,
                listState = rememberLazyListState(),
                topPadding = 0.dp,
                bottomPadding = bottomInset,
            )
        }
    }
}
