package com.nostrvault.ui.screens.podcasts

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Mic
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.podcast.PodcastFeedLoader
import com.nostrvault.data.podcast.PodcastSubscription
import com.nostrvault.ui.screens.music.MusicSectionTitle
import com.nostrvault.ui.screens.music.MusicSpinner
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.SecondaryText
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * The Podcasts tab's sections page (RESEARCH/NV_PODCASTS_PAGE_UX_2026_12_01.md §2):
 * search, My shows, New episodes, From your follows, Hop 2, Mentioned, each
 * capped with "Show all". The top-right menu ([PodcastsToolbarButtons]) picks
 * Show and Sort. A lazy list, so only rows on screen are built and only their
 * feeds are fetched. Apple twin: PodcastsTabView.swift.
 */
@Composable
fun PodcastsHomePage(model: PodcastsViewModel, listState: LazyListState, modifier: Modifier = Modifier) {
    val subs by model.store.list.collectAsState()
    val unreadable by model.store.privatePartUnreadable.collectAsState()
    val states by model.feeds.states.collectAsState()
    val fetched by model.nostrShows.shows.collectAsState()
    val result by model.discovery.result.collectAsState()
    val loading by model.discovery.isLoading.collectAsState()
    val profiles by model.profiles.collectAsState()
    val query by PodcastsTabState.query.collectAsState()
    val show by PodcastsTabState.show.collectAsState()
    val sort by PodcastsTabState.sort.collectAsState()
    val expanded by PodcastsTabState.expanded.collectAsState()

    LaunchedEffect(Unit) { model.discovery.loadIfNeeded() }
    LaunchedEffect(result) {
        model.loadProfiles(
            result.shows.mapNotNull { it.people.pubkeys.firstOrNull() } +
                result.feeds.mapNotNull { it.people.pubkeys.firstOrNull() } +
                result.mentions.mapNotNull { it.people.pubkeys.firstOrNull() },
        )
    }
    // Your shows load for their covers and New episodes, as the Subscribed list did.
    LaunchedEffect(subs) {
        subs.all.forEach { item ->
            when (item) {
                is PodcastSubscription.Feed -> model.loadFeed(item.url)
                is PodcastSubscription.Show -> if (model.nostrShows.show(item.pubkey) == null) model.loadShow(item.pubkey)
            }
        }
    }
    val feed = { url: String -> (states[PodcastSubscription.feedKey(url)] as? PodcastFeedLoader.State.Loaded)?.feed }
    // Episode lists are built off the main thread, and only when a feed or show changes, not per keystroke.
    val mine by produceState(emptyList<PodcastsMyShow>(), subs, states, fetched, result) {
        value = withContext(Dispatchers.Default) { PodcastsMyShow.of(subs.all, feed) { model.nostrShows.show(it) } }
    }
    val content by produceState<PodcastsPageContent?>(null, mine, result, states, query, show, sort, expanded, profiles) {
        value = withContext(Dispatchers.Default) {
            PodcastsPageFilter.build(mine, result, feed, query, show, sort, expanded) { profiles[it]?.bestName }
        }
    }
    val searching = query.isNotBlank()

    LazyColumn(
        modifier.fillMaxSize(),
        state = listState,
        contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 12.dp, bottom = PODCASTS_BOTTOM_CLEARANCE),
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        item(key = "search") { PodcastsSearchField(query, PodcastsTabState::setQuery) }
        val c = content ?: return@LazyColumn
        if (c.showMine && !(searching && c.myShows.isEmpty())) {
            item(key = "mine") {
                Column {
                    MusicSectionTitle("My shows")
                    PodcastMyShowsStrip(c.myShows, unreadable, searching)
                }
            }
        }
        section("New episodes", null, c.newEpisodes, PodcastsPageFilter.Section.NEW_EPISODES, expanded, { "e:${it.playKey}" }) {
            PodcastEpisodeRow(it) { PodcastsTabState.open(PodcastsPage.Episode(it)) }
        }
        section("From your follows", null, c.follows, PodcastsPageFilter.Section.FOLLOWS, expanded, { "f:${it.key}" }) {
            PodcastFoundRow(it, model, profiles)
        }
        section("Hop 2", "People your follows follow", c.hop2, PodcastsPageFilter.Section.HOP2, expanded, { "h:${it.key}" }) {
            PodcastFoundRow(it, model, profiles)
        }
        section("Mentioned", null, c.mentions, PodcastsPageFilter.Section.MENTIONED, expanded, { "m:${it.id}" }) {
            PodcastMentionRow(it, profiles)
        }
        val discoveryShown = show != PodcastsShow.MINE
        val nothingFound = c.follows.total == 0 && c.hop2.total == 0 && c.mentions.total == 0
        when {
            searching && c.isEmpty -> item(key = "no-match") {
                Text("Nothing here matches “${query.trim()}”.", color = SecondaryText, fontSize = 14.sp, modifier = Modifier.fillMaxWidth())
            }
            !searching && discoveryShown && nothingFound && !loading -> item(key = "empty") {
                PodcastEmptyState(
                    icon = { Icon(Icons.Filled.Mic, contentDescription = null, tint = SecondaryText, modifier = Modifier.size(30.dp)) },
                    title = "No shows yet",
                    text = "Shows people you follow list, publish or talk about on Nostr appear here.",
                )
            }
        }
        if (loading && discoveryShown) item(key = "loading") { MusicSpinner() }
    }
}

/** A titled section with its rows and a "Show all" / "Show fewer" button when capped. Hidden when empty. */
private fun <T> LazyListScope.section(
    title: String,
    caption: String?,
    part: PodcastsPart<T>,
    id: String,
    expanded: Set<String>,
    key: (T) -> String,
    row: @Composable (T) -> Unit,
) {
    if (part.total == 0) return
    item(key = "title:$id") {
        Column {
            MusicSectionTitle(title)
            if (caption != null) Text(caption, color = SecondaryText, fontSize = 12.sp)
        }
    }
    // Index in the key too: two rows with one key would crash the list.
    itemsIndexed(part.rows, key = { i, r -> "$id:$i:${key(r)}" }) { _, r -> row(r) }
    if (part.hasMore || id in expanded) {
        item(key = "more:$id") {
            TextButton(onClick = { PodcastsTabState.toggle(id) }) {
                Text(
                    if (id in expanded) "Show fewer" else "Show all (${part.total})",
                    color = LocalNostrVaultColors.current.primary,
                )
            }
        }
    }
}

/** "Search your shows and shows people share": filters what the app already has, no directory (design §6). */
@Composable
private fun PodcastsSearchField(query: String, onChange: (String) -> Unit) {
    OutlinedTextField(
        value = query,
        onValueChange = onChange,
        placeholder = { Text("Search your shows and shows people share") },
        leadingIcon = { Icon(Icons.Filled.Search, contentDescription = null) },
        trailingIcon = {
            if (query.isNotEmpty()) IconButton(onClick = { onChange("") }) {
                Icon(Icons.Filled.Close, contentDescription = "Clear search")
            }
        },
        singleLine = true,
        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
        shape = RoundedCornerShape(12.dp),
        modifier = Modifier.fillMaxWidth(),
    )
}
