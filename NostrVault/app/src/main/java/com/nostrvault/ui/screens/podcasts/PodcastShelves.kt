package com.nostrvault.ui.screens.podcasts

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.podcast.PodcastDiscoveryIndex
import com.nostrvault.data.podcast.PodcastShowRef
import com.nostrvault.ui.screens.music.CollectionTile
import com.nostrvault.ui.screens.music.MusicSectionTitle
import com.nostrvault.ui.theme.LocalNostrVaultColors

/** Tile sizes, as Music's: Top albums 130, Top artists 96 (round), Your artists 120. */
val PODCAST_SHELF_LEAD = 130.dp
val PODCAST_SHELF_TILE = 120.dp
val PODCAST_PERSON_TILE = 96.dp

/**
 * A shelf's title with "Show all N" / "Show fewer" at its right, as Music's
 * From your follows. Apple twin: MusicSectionHeader.
 */
@Composable
fun PodcastShelfHeader(title: String, total: Int, shown: Int, section: String?, expanded: Boolean) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) { MusicSectionTitle(title) }
        if (section != null && (expanded || total > shown)) {
            TextButton(onClick = { PodcastsTabState.toggle(section) }) {
                Text(if (expanded) "Show fewer" else "Show all $total", color = LocalNostrVaultColors.current.primary)
            }
        }
    }
}

/** A sideways shelf of show covers (Shared by your follows, New shows to try). */
@Composable
fun PodcastShowShelf(rows: List<PodcastsFound>, size: Dp, model: PodcastsViewModel, profiles: Map<String, FeedProfile>) {
    LazyRow(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        // Index in the key too: two tiles with one key would crash the row.
        itemsIndexed(rows, key = { i, r -> "$i:${r.key}" }) { _, row -> PodcastFoundTile(row, size, model, profiles) }
    }
}

/** One show cover: title, then who shared it. An RSS feed's title and cover come from the feed, fetched as the tile appears. */
@Composable
fun PodcastFoundTile(row: PodcastsFound, size: Dp, model: PodcastsViewModel, profiles: Map<String, FeedProfile>) {
    val shape = RoundedCornerShape(10.dp)
    when (row) {
        is PodcastsFound.Nostr -> CollectionTile(
            title = row.show.title ?: "Podcast on Nostr",
            subtitle = PodcastPeopleLine.who(row.show.people, profiles),
            art = row.show.imageUrl?.let(PodcastDiscoveryIndex::httpUrl),
            shape = shape, size = size,
        ) { PodcastsTabState.open(PodcastsPage.Show(PodcastShowRef.Nostr(row.show.pubkey))) }
        is PodcastsFound.Feed -> {
            LaunchedEffect(row.feed.url) { model.loadFeed(row.feed.url, publicOnly = true) }
            CollectionTile(
                title = row.parsed?.title?.takeIf { it.isNotBlank() } ?: PodcastFormat.host(row.feed.url),
                subtitle = PodcastPeopleLine.who(row.feed.people, profiles),
                art = row.parsed?.imageUrl?.let(PodcastDiscoveryIndex::httpUrl),
                shape = shape, size = size,
            ) { PodcastsTabState.open(PodcastsPage.Show(PodcastShowRef.Feed(row.feed.url))) }
        }
    }
}

/**
 * "Podcasters to follow": round avatars, as Music's Top artists. Tap opens
 * the person's profile, which has Follow. Apple twin: PodcastPeopleShelf.swift.
 */
@Composable
fun PodcastPeopleShelf(people: List<PodcastPerson>, profiles: Map<String, FeedProfile>, onOpenProfile: (String) -> Unit) {
    LazyRow(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        items(people, key = { it.pubkey }) { p ->
            val profile = profiles[p.pubkey]
            CollectionTile(
                title = profile?.bestName?.takeIf { it.isNotBlank() } ?: (p.pubkey.take(8) + "…"),
                subtitle = PodcastPeopleText.shares(p.shows),
                art = profile?.pictureURL?.let(PodcastDiscoveryIndex::httpUrl),
                shape = CircleShape, size = PODCAST_PERSON_TILE,
            ) { onOpenProfile(p.pubkey) }
        }
    }
}

object PodcastPeopleText {
    /** "Shares 1 show", "Shares 4 shows". */
    fun shares(n: Int): String = "Shares $n show${if (n == 1) "" else "s"}"
}
