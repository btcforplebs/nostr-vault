package com.nostrvault.ui.screens

import com.nostrvault.ui.components.postRow
import com.nostrvault.ui.navigation.FloatingButtonRow.floatingRowButton
import com.nostrvault.data.model.SearchFilter
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.foundation.background
import com.nostrvault.ui.components.chromeFab
import com.nostrvault.ui.components.FoldBlocked
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.ui.components.GlassPill
import com.nostrvault.ui.components.GlassScaffold
import com.nostrvault.ui.components.NoteCard
import com.nostrvault.ui.components.TrustWebDialog
import com.nostrvault.ui.navigation.LocalOpenHashtag
import com.nostrvault.ui.navigation.Screen
import com.nostrvault.ui.navigation.TabReselect
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import com.nostrvault.ui.theme.*
import kotlinx.coroutines.flow.map

@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun SearchScreen(
    onNoteClick: (String) -> Unit,
    /** Where a quoted long-form post opens; the note screen would show its Markdown source. */
    onArticleClick: (String) -> Unit,
    onProfileClick: (String) -> Unit,
    onReply: (String) -> Unit,
    onQuote: (String) -> Unit,
    onCompose: () -> Unit,
    /** Where a pasted naddr1 opens (the address screen asks the user's relays). */
    onAddressClick: (String) -> Unit = {},
    viewModel: SearchViewModel = hiltViewModel(),
    liveNowViewModel: SearchLiveNowViewModel = hiltViewModel(),
) {
    val liveStreams by liveNowViewModel.streams.collectAsState()
    val query by viewModel.query.collectAsState()
    val canSign = com.nostrvault.ui.components.rememberCanSign()
    val recentSearches by viewModel.recentSearches.collectAsState()
    val trendingHashtags by viewModel.trendingHashtags.collectAsState()
    val suggestedProfiles by viewModel.suggestedProfiles.collectAsState()
    val recommendedPeople by viewModel.recommendedPeople.collectAsState()
    val topics by viewModel.topics.collectAsState()
    val pickedNotes by viewModel.pickedNotes.collectAsState()
    val profiles by viewModel.profiles.collectAsState()
    val colors = LocalNostrVaultColors.current
    // The post bar's Web of Trust button: the author whose map is open.
    var trustWebAuthor by remember { mutableStateOf<String?>(null) }
    var zapTarget by remember { mutableStateOf<com.nostrvault.ui.components.NoteZapTarget?>(null) }
    // Tapping the Search tab while it shows scrolls to the top, as iOS does.
    val discoveryListState = rememberLazyListState()
    val resultsListState = rememberLazyListState()
    LaunchedEffect(Unit) {
        TabReselect.of(Screen.Search).collect {
            discoveryListState.animateScrollToItem(0)
            resultsListState.animateScrollToItem(0)
        }
    }

    val openHashtag = LocalOpenHashtag.current
    val keyboard = LocalSoftwareKeyboardController.current
    val focusManager = LocalFocusManager.current
    val hideKeyboard = { keyboard?.hide(); focusManager.clearFocus() }
    val namedPeople = remember(recommendedPeople, profiles) { namedRecommendedPeople(recommendedPeople, profiles) }

    val actions = SearchResultActions(
        onPerson = onProfileClick,
        onNoteClick = onNoteClick,
        onArticleClick = onArticleClick,
        onProfileClick = onProfileClick,
        onReply = onReply,
        onQuote = onQuote,
    )
    // "For you" picks use the results' note card.
    val noteCard: @Composable (com.nostrvault.data.model.FeedNote) -> Unit = { note ->
        SearchNoteCard(note, viewModel, actions, onTrustWeb = { trustWebAuthor = it }, onZapTarget = { zapTarget = it })
    }

    // Handle direct bech32 lookup navigation
    LaunchedEffect(Unit) {
        viewModel.directLookup.collect { result ->
            when (result) {
                is SearchViewModel.DirectLookupResult.NavigateToNote -> onNoteClick(result.noteId)
                is SearchViewModel.DirectLookupResult.NavigateToProfile -> onProfileClick(result.pubkey)
                is SearchViewModel.DirectLookupResult.NavigateToAddress -> onAddressClick(result.naddr)
            }
        }
    }

    GlassScaffold(
        toolbar = {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .statusBarsPadding()
                    .padding(horizontal = 12.dp, vertical = 8.dp),
            ) {
                GlobalSearchBar(viewModel, onClear = { viewModel.clearSearch(); hideKeyboard() }, onSubmit = hideKeyboard)
            }
        },
        floatingActionButton = {
            // The same gradient "Post" capsule as the feed, folding with the bars.
            // None for a read-only sign-in: it can't sign a post.
            // FoldBlocked alone reads the fold: its halfway flip never recomposes
            // the button (#1437).
            if (canSign) FoldBlocked(whenFolded = true, modifier = Modifier.chromeFab()) {
                Surface(
                    onClick = onCompose,
                    shape = RoundedCornerShape(50),
                    color = Color.Transparent,
                    modifier = Modifier
                        .floatingRowButton()
                        .shadow(
                            elevation = 8.dp,
                            shape = RoundedCornerShape(50),
                            ambientColor = colors.primary.copy(alpha = 0.35f),
                            spotColor = colors.primary.copy(alpha = 0.35f),
                        ),
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        modifier = Modifier
                            .background(Brush.linearGradient(listOf(colors.primary, colors.primaryLight)), RoundedCornerShape(50))
                            .height(48.dp)
                            .padding(horizontal = 18.dp),
                    ) {
                        Icon(NostrVaultIcons.Compose, contentDescription = null, tint = OnAccent, modifier = Modifier.size(18.dp))
                        Text("Post", color = OnAccent, fontSize = 14.sp, fontWeight = FontWeight.Bold)
                    }
                }
            }
        },
    ) { padding ->
      // A tap on the background hides the keyboard (iOS onTapGesture); rows keep their own taps.
      Box(Modifier.fillMaxSize().pointerInput(Unit) { detectTapGestures { hideKeyboard() } }) {
        if (query.length < 2) {
            // Live now asks only while this start page shows.
            SearchLiveNowEffect(liveNowViewModel)
            // It usually lands after the sections below it, and a LazyColumn
            // keeps its first item in place when one is added above: at the
            // top, go back up so the new section shows instead of sitting
            // just off screen.
            val liveShown = liveStreams.isNotEmpty()
            LaunchedEffect(liveShown) {
                if (liveShown && discoveryListState.firstVisibleItemIndex <= 1) discoveryListState.scrollToItem(0)
            }
            // Empty state with discovery sections
            val hasDiscovery = liveStreams.isNotEmpty() || recentSearches.isNotEmpty() ||
                trendingHashtags.isNotEmpty() ||
                suggestedProfiles.isNotEmpty() ||
                namedPeople.isNotEmpty() || topics.isNotEmpty() || pickedNotes.isNotEmpty()

            if (hasDiscovery) {
                LazyColumn(
                    state = discoveryListState,
                    contentPadding = PaddingValues(
                        top = padding.calculateTopPadding() + 16.dp,
                        bottom = padding.calculateBottomPadding() + 88.dp,
                        start = 16.dp,
                        end = 16.dp,
                    ),
                    modifier = Modifier.fillMaxSize(),
                ) {
                    // Follows who are on air, first.
                    if (liveStreams.isNotEmpty()) {
                        item(key = "live-now") { SearchLiveNowSection(liveStreams, profiles) }
                    }
                    recentSearchesSection(recentSearches, onPick = viewModel::setQuery, onClear = viewModel::clearRecentSearches)

                    searchRecommendationsSection(
                        people = namedPeople,
                        topics = topics,
                        notes = pickedNotes,
                        colors = colors,
                        onProfile = onProfileClick,
                        onTopic = { tag -> if (openHashtag != null) openHashtag(tag) else viewModel.setQuery("#$tag") },
                        noteContent = noteCard,
                    )

                    trendingHashtagsSection(trendingHashtags, colors, onTag = { tag -> if (openHashtag != null) openHashtag(tag) else viewModel.setQuery("#$tag") })

                    // Suggested profiles section
                    if (suggestedProfiles.isNotEmpty()) {
                        item {
                            Text(
                                "Active in your feed",
                                color = SecondaryText,
                                fontSize = 13.sp,
                                fontWeight = FontWeight.SemiBold,
                            )
                            Spacer(Modifier.height(10.dp))
                        }
                        items(suggestedProfiles, key = { it.first }) { (pubkey, profile) ->
                            SuggestedProfileRow(
                                profile = profile,
                                onClick = { onProfileClick(pubkey) },
                            )
                        }
                    }
                }
            } else {
                SearchFallbackState(Modifier.padding(padding))
            }
        } else {
            GlobalSearchResultsList(
                viewModel = viewModel,
                actions = actions,
                listState = resultsListState,
                topPadding = padding.calculateTopPadding(),
                bottomPadding = padding.calculateBottomPadding(),
            )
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
            onProfileClick = onProfileClick,
            onDismiss = { trustWebAuthor = null },
        )
    }
}
