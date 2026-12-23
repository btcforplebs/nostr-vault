package com.nostrvault.ui.screens.podcasts

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.podcast.DiscoveredPodcastFeed
import com.nostrvault.data.podcast.PodcastDiscoveryIndex
import com.nostrvault.data.podcast.PodcastShowRef
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText

/**
 * A show your follows or Hop 2 shared, as a row in a shelf's "Show all" list: a Nostr show, or an RSS feed someone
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
            LaunchedEffect(feed.url) { model.loadFeed(feed.url, publicOnly = true) }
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
