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
import com.nostrvault.data.podcast.PodcastId
import com.nostrvault.data.podcast.PodcastMention
import com.nostrvault.data.podcast.PodcastShowRef
import com.nostrvault.ui.theme.Ink
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText

/**
 * A show your follows or Hop 2 shared: a Nostr show, or an RSS feed someone
 * listed or linked. A feed's title and cover come from the feed itself,
 * fetched as the row appears; a feed whose publisher asked apps not to list it
 * (`itunes:block`) is left out by [PodcastsPageFilter]. Apple twin: PodcastFoundRow.
 */
@Composable
fun PodcastFoundRow(row: PodcastsFound, model: PodcastsViewModel, profiles: Map<String, FeedProfile>) {
    when (row) {
        is PodcastsFound.Nostr -> PodcastShowRow(
            title = row.show.title ?: "Podcast on Nostr",
            subtitle = PodcastPeopleLine.text(row.show.people, "Shared", profiles),
            art = row.show.imageUrl?.let(PodcastDiscoveryIndex::httpUrl),
            badge = "Nostr",
        ) { PodcastsTabState.open(PodcastsPage.Show(PodcastShowRef.Nostr(row.show.pubkey))) }
        is PodcastsFound.Feed -> {
            val feed = row.feed
            // Fetched as the row scrolls into view; the page's list is lazy, so rows below the fold wait.
            LaunchedEffect(feed.url) { model.loadFeed(feed.url) }
            val parsed = row.parsed
            val verb = if (DiscoveredPodcastFeed.Source.FAVORITES in feed.sources) "Listed" else "Linked"
            PodcastShowRow(
                title = parsed?.title?.takeIf { it.isNotBlank() } ?: PodcastFormat.host(feed.url),
                subtitle = PodcastPeopleLine.text(feed.people, verb, profiles),
                art = parsed?.imageUrl?.let(PodcastDiscoveryIndex::httpUrl),
            ) { PodcastsTabState.open(PodcastsPage.Show(PodcastShowRef.Feed(feed.url))) }
        }
    }
}

/** An episode or show people mentioned with NIP-73 tags; usually no audio on Nostr, so it opens its web page. */
@Composable
fun PodcastMentionRow(mention: PodcastMention, profiles: Map<String, FeedProfile>) {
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
