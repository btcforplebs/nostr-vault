package com.nostrvault.ui.screens.podcasts

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.OpenInNew
import androidx.compose.material.icons.filled.GraphicEq
import androidx.compose.material.icons.filled.Mic
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.podcast.DiscoveredPodcastFeed
import com.nostrvault.data.podcast.PodcastDiscoveryIndex
import com.nostrvault.data.podcast.PodcastFeedLoader
import com.nostrvault.data.podcast.PodcastId
import com.nostrvault.data.podcast.PodcastMention
import com.nostrvault.data.podcast.PodcastShowRef
import com.nostrvault.ui.screens.music.MusicSectionTitle
import com.nostrvault.ui.screens.music.MusicSpinner
import com.nostrvault.ui.theme.Ink
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText

/**
 * "From your follows": shows your follows and Hop 2 list, publish and talk
 * about, from B5's discovery (WoT gate already applied). Listed feeds show
 * their own title and cover once fetched; episodes people only mentioned
 * (usually Fountain notes, no audio link on Nostr) link out.
 * Apple twin: PodcastFollowsSection.swift.
 */
@Composable
fun PodcastFollowsSection(model: PodcastsViewModel) {
    val result by model.discovery.result.collectAsState()
    val loading by model.discovery.isLoading.collectAsState()
    val profiles by model.profiles.collectAsState()
    LaunchedEffect(Unit) { model.discovery.loadIfNeeded() }
    LaunchedEffect(result) {
        model.loadProfiles(
            result.shows.mapNotNull { it.people.pubkeys.firstOrNull() } +
                result.feeds.mapNotNull { it.people.pubkeys.firstOrNull() } +
                result.mentions.mapNotNull { it.people.pubkeys.firstOrNull() },
        )
    }
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        if (result.isEmpty) {
            PodcastEmptyState(
                icon = { Icon(Icons.Filled.Mic, contentDescription = null, tint = SecondaryText, modifier = Modifier.size(30.dp)) },
                title = if (loading) "Looking for shows…" else "No shows yet",
                text = "Shows people you follow list, publish or talk about on Nostr appear here.",
            )
        } else {
            if (result.shows.isNotEmpty() || result.feeds.isNotEmpty()) {
                MusicSectionTitle("Shows")
                result.shows.forEach { show ->
                    PodcastShowRow(
                        title = show.title ?: "Podcast on Nostr",
                        subtitle = PodcastPeopleLine.text(show.people, "Shared", profiles),
                        art = show.imageUrl?.let(PodcastDiscoveryIndex::httpUrl),
                        badge = "Nostr",
                    ) { PodcastsTabState.open(PodcastsPage.Show(PodcastShowRef.Nostr(show.pubkey))) }
                }
                result.feeds.forEach { feed -> PodcastDiscoveredFeedRow(feed, model, profiles) }
            }
            if (result.mentions.isNotEmpty()) {
                MusicSectionTitle("Mentioned")
                result.mentions.forEach { PodcastMentionRow(it, profiles) }
            }
        }
        if (loading) MusicSpinner()
    }
}

/**
 * An RSS feed someone listed or linked. Its title and cover come from the feed
 * itself, fetched as the row appears; a feed whose publisher asked apps not to
 * list it (`itunes:block`) is left out.
 */
@Composable
private fun PodcastDiscoveredFeedRow(feed: DiscoveredPodcastFeed, model: PodcastsViewModel, profiles: Map<String, FeedProfile>) {
    val states by model.feeds.states.collectAsState()
    LaunchedEffect(feed.url) { model.loadFeed(feed.url) }
    val parsed = (states[com.nostrvault.data.podcast.PodcastSubscription.feedKey(feed.url)] as? PodcastFeedLoader.State.Loaded)?.feed
    if (parsed?.isBlocked == true) return
    val verb = if (DiscoveredPodcastFeed.Source.FAVORITES in feed.sources) "Listed" else "Linked"
    PodcastShowRow(
        title = parsed?.title?.takeIf { it.isNotBlank() } ?: PodcastFormat.host(feed.url),
        subtitle = PodcastPeopleLine.text(feed.people, verb, profiles),
        art = parsed?.imageUrl?.let(PodcastDiscoveryIndex::httpUrl),
    ) { PodcastsTabState.open(PodcastsPage.Show(PodcastShowRef.Feed(feed.url))) }
}

/** An episode or show people mentioned with NIP-73 tags; usually no audio on Nostr, so it opens its web page. */
@Composable
private fun PodcastMentionRow(mention: PodcastMention, profiles: Map<String, FeedProfile>) {
    val uri = LocalUriHandler.current
    val link = mention.hint?.let(PodcastDiscoveryIndex::httpUrl)
    val isEpisode = mention.podcastId is PodcastId.Episode
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        modifier = Modifier.fillMaxWidth()
            .clickable(enabled = link != null, role = Role.Button) { link?.let { runCatching { uri.openUri(it) } } }
            .padding(vertical = 4.dp),
    ) {
        Box(Modifier.size(40.dp).background(Ink.copy(alpha = 0.08f), RoundedCornerShape(8.dp)), contentAlignment = Alignment.Center) {
            Icon(if (isEpisode) Icons.Filled.GraphicEq else Icons.Filled.Mic, contentDescription = null, tint = SecondaryText)
        }
        Column(Modifier.weight(1f)) {
            Text(
                link?.let(PodcastFormat::host) ?: if (isEpisode) "An episode" else "A show",
                color = PrimaryText, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis,
            )
            Text(PodcastPeopleLine.text(mention.people, "Mentioned", profiles), color = SecondaryText, fontSize = 13.sp, maxLines = 1)
        }
        if (link != null) Icon(Icons.AutoMirrored.Filled.OpenInNew, contentDescription = null, tint = SecondaryText, modifier = Modifier.size(16.dp))
    }
}

/** The tab's empty states: an icon, a title, one line. */
@Composable
fun PodcastEmptyState(icon: @Composable () -> Unit, title: String, text: String, action: (@Composable () -> Unit)? = null) {
    Column(
        Modifier.fillMaxWidth().padding(vertical = 36.dp, horizontal = 16.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        icon()
        Text(title, color = PrimaryText, fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
        Text(text, color = SecondaryText, fontSize = 13.sp, textAlign = TextAlign.Center)
        action?.invoke()
    }
}
