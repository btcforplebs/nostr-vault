package com.nostrvault.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.ui.navigation.LocalOpenHashtag
import com.nostrvault.ui.screens.GlobalSearchBar
import com.nostrvault.ui.screens.GlobalSearchResultsList
import com.nostrvault.ui.screens.SearchResultActions
import com.nostrvault.ui.screens.SearchViewModel
import com.nostrvault.ui.screens.recentSearchesSection
import com.nostrvault.ui.screens.trendingHashtagsSection
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.Surface2

/** Where the WoT page's search opens what it finds, besides people (they centre the globe). */
class WotSearchNav(
    val onNoteClick: (String) -> Unit,
    val onArticleClick: (String) -> Unit,
    val onReply: (String) -> Unit,
    val onQuote: (String) -> Unit,
    val onAddressClick: (String) -> Unit,
)

/**
 * The WoT page's search: the app's global search (Users, Notes, Hashtags,
 * Links; who/when filter; outside-your-web fold) in a panel over the globe.
 * A Users row, or a pasted npub, centres the globe on that person through
 * [onPerson]. Before you type it shows recent searches and trending tags.
 *
 * The query lives in the search model, kept with the tab; [stillOpen] says
 * whether the panel went away for good (then the query is cleared, as the
 * old people search cleared on close) or only for a tab switch.
 */
@Composable
internal fun ColumnScope.WotGlobalSearch(
    onPerson: (String) -> Unit,
    onProfileClick: (String) -> Unit,
    nav: WotSearchNav?,
    stillOpen: () -> Boolean,
    bottomInset: Dp,
) {
    val viewModel: SearchViewModel = hiltViewModel()
    val query by viewModel.query.collectAsState()
    val recentSearches by viewModel.recentSearches.collectAsState()
    val trendingHashtags by viewModel.trendingHashtags.collectAsState()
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
    )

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

    // Above the keyboard when it's up, else above the tab bar.
    val ime = WindowInsets.ime.asPaddingValues().calculateBottomPadding()
    val bottom = maxOf(ime, bottomInset) + 8.dp
    Column(
        Modifier
            .weight(1f)
            .padding(start = 12.dp, end = 12.dp, bottom = bottom)
            .widthIn(max = 640.dp)
            .fillMaxWidth()
            .shadow(12.dp, RoundedCornerShape(14.dp))
            .clip(RoundedCornerShape(14.dp))
            .background(Surface2.copy(alpha = 0.97f)),
    ) {
        GlobalSearchBar(
            viewModel = viewModel,
            onClear = { viewModel.clearSearch(); hideKeyboard() },
            onSubmit = hideKeyboard,
            autoFocus = true,
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
        )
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
                    contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 8.dp, bottom = 16.dp),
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
                bottomPadding = 0.dp,
            )
        }
    }
}
