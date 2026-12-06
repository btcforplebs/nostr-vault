package com.nostrvault.ui.screens.podcasts

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Check
import androidx.compose.material3.Button
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.audio.AudioCommentTarget
import com.nostrvault.data.audio.AudioZapItem
import com.nostrvault.data.podcast.PodcastDiscoveryIndex
import com.nostrvault.data.podcast.PodcastId
import com.nostrvault.data.podcast.PodcasterZap
import com.nostrvault.ui.screens.audio.AudioCommentsView
import com.nostrvault.data.podcast.PodcastEpisodeRef
import com.nostrvault.data.podcast.PodcastFeedLoader
import com.nostrvault.data.podcast.PodcastShowRef
import com.nostrvault.data.podcast.PodcastSubscription
import com.nostrvault.data.podcast.PodcastText
import com.nostrvault.ui.screens.music.Artwork
import com.nostrvault.ui.screens.music.MusicBackButton
import com.nostrvault.ui.screens.music.MusicSectionTitle
import com.nostrvault.ui.screens.music.MusicSpinner
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText

/** What the show page shows, from either kind of show. */
private data class ShowContent(
    val title: String,
    val author: String? = null,
    val summary: String? = null,
    val art: String? = null,
    val license: String? = null,
    val linkedNpub: String? = null,
    val isBlocked: Boolean = false,
    val episodes: List<PodcastEpisodeRef>,
    /** The show's NIP-73 ID, which show comments, likes and zaps name. */
    val podcastId: PodcastId? = null,
    /** A Nostr show's verified hosts and those it only names (PodcastHostClaims). */
    val hosts: List<String> = emptyList(),
    val claimedHosts: List<String> = emptyList(),
)

/**
 * A show's page: cover, title, Subscribe, notes, then its episodes newest
 * first. An RSS show is read from its own feed; a Nostr show from its key's
 * events. Apple twin: PodcastShowPage.swift with B7 comments and B8 zaps.
 */
@Composable
fun PodcastShowPage(show: PodcastShowRef, model: PodcastsViewModel, onBack: () -> Unit) {
    val states by model.feeds.states.collectAsState()
    val nostrShows by model.nostrShows.shows.collectAsState()
    val discovered by model.discovery.result.collectAsState()
    LaunchedEffect(show) {
        when (show) {
            is PodcastShowRef.Feed -> model.loadFeed(show.url)
            is PodcastShowRef.Nostr -> if (model.nostrShows.show(show.pubkey) == null) model.loadShow(show.pubkey)
        }
    }
    val content: ShowContent?
    var failure: String? = null
    when (show) {
        is PodcastShowRef.Feed -> when (val state = states[PodcastSubscription.feedKey(show.url)]) {
            is PodcastFeedLoader.State.Loaded -> {
                val feed = state.feed
                content = ShowContent(
                    title = feed.title.ifBlank { PodcastFormat.host(show.url) },
                    author = feed.author, summary = feed.summary?.let(PodcastText::plain),
                    art = feed.imageUrl?.let(PodcastDiscoveryIndex::httpUrl),
                    license = feed.license, linkedNpub = feed.linkedNpub, isBlocked = feed.isBlocked,
                    episodes = feed.playableEpisodes.mapNotNull { PodcastEpisodeRef.of(it, feed, show.url) },
                    podcastId = PodcasterZap.showId(feed, show.url),
                )
            }
            is PodcastFeedLoader.State.Failed -> { content = null; failure = state.message }
            else -> content = null
        }
        is PodcastShowRef.Nostr -> {
            // Discovery's copy when it has episodes, else the one fetched for this page.
            val key = show.pubkey.lowercase()
            val found = discovered.shows.firstOrNull { it.pubkey == key && it.episodes.isNotEmpty() } ?: nostrShows[key]
            content = found?.let { s ->
                ShowContent(
                    title = s.title ?: "Podcast on Nostr",
                    summary = s.summary?.let(PodcastText::plain),
                    art = s.imageUrl?.let(PodcastDiscoveryIndex::httpUrl),
                    episodes = s.episodes.mapNotNull { PodcastEpisodeRef.of(it, s) },
                    hosts = s.hosts, claimedHosts = s.claimedHosts,
                )
            }
        }
    }

    Column(verticalArrangement = Arrangement.spacedBy(16.dp)) {
        MusicBackButton(onBack)
        when {
            content != null -> {
                Header(content, show, model)
                if (content.isBlocked) Text("The publisher asked apps not to list this show.", color = SecondaryText, fontSize = 13.sp)
                MusicSectionTitle("Episodes")
                if (content.episodes.isEmpty()) {
                    Text("No episodes to play yet.", color = SecondaryText, fontSize = 14.sp)
                } else {
                    Column {
                        content.episodes.forEach { episode ->
                            PodcastEpisodeRow(episode) { PodcastsTabState.open(PodcastsPage.Episode(episode)) }
                            HorizontalDivider()
                        }
                    }
                }
                content.podcastId?.let { id ->
                    HorizontalDivider()
                    AudioCommentsView(AudioCommentTarget.Podcast(id, null))
                }
            }
            failure != null -> {
                Text(failure, color = SecondaryText, fontSize = 14.sp)
                TextButton(onClick = {
                    when (show) {
                        is PodcastShowRef.Feed -> model.loadFeed(show.url, force = true)
                        is PodcastShowRef.Nostr -> model.loadShow(show.pubkey, force = true)
                    }
                }) { Text("Try again") }
            }
            else -> MusicSpinner()
        }
    }
}

@Composable
private fun Header(c: ShowContent, show: PodcastShowRef, model: PodcastsViewModel) {
    var notesExpanded by rememberSaveable { mutableStateOf(false) }
    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Row(horizontalArrangement = Arrangement.spacedBy(14.dp)) {
            Artwork(c.art, 110.dp, RoundedCornerShape(12.dp))
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(c.title, color = PrimaryText, fontSize = 20.sp, fontWeight = FontWeight.Bold, maxLines = 3, modifier = Modifier.semantics { heading() })
                c.author?.let { Text(it, color = SecondaryText, fontSize = 14.sp, maxLines = 2) }
                PodcastHostsLine(c.hosts, c.claimedHosts, model)
                SubscribeButton(show.subscription, model)
            }
        }
        c.summary?.takeIf { it.isNotEmpty() }?.let {
            Text(
                it, color = PrimaryText, fontSize = 14.sp, maxLines = if (notesExpanded) Int.MAX_VALUE else 4,
                modifier = Modifier.clickable { notesExpanded = !notesExpanded },
            )
        }
        // A feed's npub is its own claim, read out as "linked by the feed" (B4, B8).
        // A Nostr show pays its verified host, never the show key (Tron M1).
        PodcasterZap.podcaster(show, c.linkedNpub, c.hosts)?.let { who ->
            PodcasterZapRow(who, AudioZapItem(c.podcastId?.let { AudioCommentTarget.Podcast(it, null) }))
        }
        c.license?.let { Text("License: $it", color = SecondaryText, fontSize = 12.sp) }
    }
}

@Composable
private fun SubscribeButton(item: PodcastSubscription, model: PodcastsViewModel) {
    val store = model.store
    val list by store.list.collectAsState()
    val saving by store.isSaving.collectAsState()
    val subscribed = list.contains(item)
    Button(onClick = { if (subscribed) store.unsubscribe(item) else store.subscribe(item) }, enabled = store.canEdit && !saving) {
        Icon(if (subscribed) Icons.Filled.Check else Icons.Filled.Add, contentDescription = null, modifier = Modifier.size(18.dp))
        Text(if (subscribed) " Subscribed" else " Subscribe")
    }
}
