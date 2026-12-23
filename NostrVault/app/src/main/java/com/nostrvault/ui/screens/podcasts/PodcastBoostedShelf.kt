package com.nostrvault.ui.screens.podcasts

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.unit.dp
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.podcast.PodcastBoosts
import com.nostrvault.data.podcast.PodcastDiscoveryIndex
import com.nostrvault.data.podcast.PodcastShowRef
import com.nostrvault.ui.screens.music.CollectionTile

/**
 * "Boosted by people you follow" (RESEARCH/NV_PODCAST_BOOSTED_BY_FOLLOWS_2026_12_06.md §4a):
 * the episodes and shows your follows boosted in the last 30 days, most
 * boosters first. Read-only: no boost button here; the episode page keeps its
 * own. Each tile says "Boosted by Henrik" or "Boosted by Henrik + 2". A boost
 * the page can't resolve to a feed it knows shows the booster's face and
 * words, and opens the boost's own link only when tapped. Hidden when empty.
 * Web twin: PodcastBoostedSection.jsx; Apple: PodcastBoostedSection.swift.
 */
fun LazyListScope.boostedShelf(
    part: PodcastsPart<PodcastBoostTile>,
    expanded: Set<String>,
    model: PodcastsViewModel,
    profiles: Map<String, FeedProfile>,
) {
    if (part.total == 0) return
    val id = PodcastsPageFilter.Section.BOOSTED
    val open = id in expanded
    item(key = "title:$id") { PodcastShelfHeader(TITLE, part.total, part.rows.size, id, open) }
    if (open) {
        itemsIndexed(part.rows, key = { i, t -> "$id:$i:${t.key}" }) { _, t -> PodcastBoostRowItem(t, model, profiles) }
    } else {
        item(key = "shelf:$id") {
            LazyRow(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                itemsIndexed(part.rows, key = { i, t -> "$i:${t.key}" }) { _, t -> PodcastBoostTileItem(t, model, profiles) }
            }
        }
    }
}

private const val TITLE = "Boosted by people you follow"

private fun line(t: PodcastBoostTile, profiles: Map<String, FeedProfile>) =
    PodcastBoosts.line(t.row.boosters) { profiles[it]?.bestName }

/** A text tile's picture: the first booster's face. */
private fun art(t: PodcastBoostTile, profiles: Map<String, FeedProfile>): String? =
    t.art ?: if (t.isText) profiles[t.row.boosters.firstOrNull()]?.pictureURL?.let(PodcastDiscoveryIndex::httpUrl) else null

@Composable
private fun onTap(t: PodcastBoostTile): () -> Unit {
    val uri = LocalUriHandler.current
    return {
        when {
            t.episode != null -> PodcastsTabState.open(PodcastsPage.Episode(t.episode))
            t.show != null -> PodcastsTabState.open(PodcastsPage.Show(t.show))
            // Opened only on a tap, never fetched by the app.
            t.link != null -> runCatching { uri.openUri(t.link) }
        }
    }
}

/** Fetch the feed behind a tile as it appears, so the boosted item can be found in it. */
@Composable
private fun LoadFeedOf(t: PodcastBoostTile, model: PodcastsViewModel) {
    val url = (t.show as? PodcastShowRef.Feed)?.url
    if (url != null && t.episode == null) LaunchedEffect(url) { model.loadFeed(url, publicOnly = true) }
}

@Composable
private fun PodcastBoostTileItem(t: PodcastBoostTile, model: PodcastsViewModel, profiles: Map<String, FeedProfile>) {
    LoadFeedOf(t, model)
    CollectionTile(
        title = t.title,
        subtitle = line(t, profiles),
        art = art(t, profiles),
        shape = if (t.isText) CircleShape else RoundedCornerShape(10.dp),
        size = PODCAST_SHELF_TILE,
        onClick = onTap(t),
    )
}

@Composable
private fun PodcastBoostRowItem(t: PodcastBoostTile, model: PodcastsViewModel, profiles: Map<String, FeedProfile>) {
    LoadFeedOf(t, model)
    PodcastShowRow(title = t.title, subtitle = line(t, profiles), art = art(t, profiles), onClick = onTap(t))
}
