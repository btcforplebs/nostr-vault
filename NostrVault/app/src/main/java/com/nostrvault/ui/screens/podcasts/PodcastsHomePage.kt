package com.nostrvault.ui.screens.podcasts

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.podcast.PodcastFeedLoader
import com.nostrvault.data.podcast.PodcastSubscription
import com.nostrvault.ui.screens.music.MusicSectionTitle
import com.nostrvault.ui.screens.music.MusicSpinner
import com.nostrvault.ui.theme.SecondaryText
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * The Podcasts tab's page in Music's shape (RESEARCH/NV_PODCASTS_MUSIC_STYLE_2026_12_01.md §2):
 * search, then shelves: Shared by your follows, Boosted by people you follow, Podcasters to follow (round
 * people), New shows to try, New episodes, Your shows with the + tile. No
 * filter menu: the shelves are the order (Logen 2026-12-01). A lazy list, so
 * only shelves on screen are built and only their feeds are fetched.
 * Apple twin: PodcastsTabView.swift.
 */
@Composable
fun PodcastsHomePage(model: PodcastsViewModel, listState: LazyListState, onOpenProfile: (String) -> Unit, modifier: Modifier = Modifier) {
    val subs by model.store.list.collectAsState()
    val unreadable by model.store.privatePartUnreadable.collectAsState()
    val states by model.feeds.states.collectAsState()
    val fetched by model.nostrShows.shows.collectAsState()
    val result by model.discovery.result.collectAsState()
    val loading by model.discovery.isLoading.collectAsState()
    val profiles by model.profiles.collectAsState()
    val query by PodcastsTabState.query.collectAsState()
    val expanded by PodcastsTabState.expanded.collectAsState()

    LaunchedEffect(Unit) { model.discovery.loadIfNeeded() }
    // Who shared each show, and every possible podcaster for the people shelf.
    LaunchedEffect(result) {
        model.loadProfiles(
            result.shows.flatMap { it.people.pubkeys + it.pubkey + it.hosts } +
                result.feeds.flatMap { it.people.pubkeys } +
                result.boosted.flatMap { it.boosters.take(1) },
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
    val content by produceState<PodcastsPageContent?>(null, mine, result, states, query, expanded, profiles) {
        value = withContext(Dispatchers.Default) {
            PodcastsPageFilter.build(
                mine, result, feed, query, expanded, { profiles[it]?.bestName }, model.peopleSkip(),
                feedFailed = { states[PodcastSubscription.feedKey(it)] is PodcastFeedLoader.State.Failed },
            )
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
        showShelf("Shared by your follows", c.follows, PodcastsPageFilter.Section.FOLLOWS, expanded, PODCAST_SHELF_LEAD, model, profiles)
        boostedShelf(c.boosted, expanded, model, profiles)
        if (c.people.isNotEmpty()) item(key = "people") {
            Column {
                PodcastShelfHeader("Podcasters to follow", c.people.size, c.people.size, null, false)
                PodcastPeopleShelf(c.people, profiles, onOpenProfile)
            }
        }
        showShelf("New shows to try", c.tryNew, PodcastsPageFilter.Section.TRY_NEW, expanded, PODCAST_SHELF_TILE, model, profiles)
        if (c.newEpisodes.total > 0) {
            val id = PodcastsPageFilter.Section.NEW_EPISODES
            item(key = "title:$id") { PodcastShelfHeader("New episodes", c.newEpisodes.total, c.newEpisodes.rows.size, id, id in expanded) }
            // Index in the key too: two rows with one key would crash the list.
            itemsIndexed(c.newEpisodes.rows, key = { i, e -> "$id:$i:${e.playKey}" }) { _, e ->
                PodcastEpisodeRow(e) { PodcastsTabState.open(PodcastsPage.Episode(e)) }
            }
        }
        if (!(searching && c.myShows.isEmpty())) {
            item(key = "mine") {
                Column {
                    MusicSectionTitle("Your shows")
                    PodcastMyShowsStrip(c.myShows, unreadable, searching)
                }
            }
        }
        // Your own shows on Nostr (F4 P2-D).
        item(key = "published") { com.nostrvault.ui.screens.podcasts.publish.PodcastPublishedShowsSection(searching) }
        when {
            searching && c.isEmpty -> item(key = "no-match") {
                Text("Nothing here matches “${query.trim()}”.", color = SecondaryText, fontSize = 14.sp, modifier = Modifier.fillMaxWidth())
            }
            !searching && c.discoveryEmpty && !loading -> item(key = "empty") {
                Text(
                    "Shows the people you follow share appear here.",
                    color = SecondaryText, fontSize = 14.sp, modifier = Modifier.fillMaxWidth().padding(top = 12.dp),
                )
            }
        }
        if (loading) item(key = "loading") { MusicSpinner() }
    }
}

/** A cover shelf with "Show all N" in its header; open, it lists every show as a row. Hidden when empty. */
private fun LazyListScope.showShelf(
    title: String,
    part: PodcastsPart<PodcastsFound>,
    id: String,
    expanded: Set<String>,
    size: Dp,
    model: PodcastsViewModel,
    profiles: Map<String, FeedProfile>,
) {
    if (part.total == 0) return
    val open = id in expanded
    item(key = "title:$id") { PodcastShelfHeader(title, part.total, part.rows.size, id, open) }
    if (open) {
        itemsIndexed(part.rows, key = { i, r -> "$id:$i:${r.key}" }) { _, r -> PodcastFoundRow(r, model, profiles) }
    } else {
        item(key = "shelf:$id") { PodcastShowShelf(part.rows, size, model, profiles) }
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
