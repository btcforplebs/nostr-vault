package com.nostrvault.ui.screens.podcasts

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.StarBorder
import androidx.compose.material3.Icon
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.podcast.PodcastDiscoveryIndex
import com.nostrvault.data.podcast.PodcastFeedLoader
import com.nostrvault.data.podcast.PodcastShowRef
import com.nostrvault.data.podcast.PodcastSubscription
import com.nostrvault.ui.theme.Ink
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText

/**
 * "Subscribed": the shows in your kind 10054, and the "Share my shows" switch.
 * Off by default: the list is encrypted to your key and only your devices read
 * it (Logen 2026-12-01, call C). Apple twin: PodcastSubscribedSection.swift.
 */
@Composable
fun PodcastSubscribedSection(model: PodcastsViewModel) {
    val store = model.store
    val list by store.list.collectAsState()
    val shared by store.isShared.collectAsState()
    val saving by store.isSaving.collectAsState()
    val unreadable by store.privatePartUnreadable.collectAsState()
    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Column(
            Modifier.fillMaxWidth().background(Ink.copy(alpha = 0.06f), RoundedCornerShape(10.dp)).padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Share my shows", color = PrimaryText, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
                Switch(checked = shared, onCheckedChange = store::setShared, enabled = store.canEdit && !saving)
            }
            Text(
                if (shared) "Anyone can see the shows you subscribe to, and your followers' apps can suggest them."
                else "Your shows are encrypted to your key. Only your devices can read them.",
                color = SecondaryText, fontSize = 12.sp,
            )
        }
        if (unreadable) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Filled.Lock, contentDescription = null, tint = SecondaryText, modifier = Modifier.size(16.dp).padding(end = 4.dp))
                Text("Some of your shows are private and can't be opened on this device.", color = SecondaryText, fontSize = 13.sp)
            }
        }
        if (list.isEmpty) {
            PodcastEmptyState(
                icon = { Icon(Icons.Filled.StarBorder, contentDescription = null, tint = SecondaryText, modifier = Modifier.size(30.dp)) },
                title = "No subscriptions yet",
                text = "Subscribe from a show's page, or add a show by its RSS link.",
            ) { TextButton(onClick = { PodcastsTabState.select(PodcastsSection.ADD) }) { Text("Add RSS link") } }
        } else {
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                list.all.forEach { PodcastSubscribedRow(it, model) }
            }
        }
    }
}

/** One subscription, with its title and cover from the feed or show. */
@Composable
private fun PodcastSubscribedRow(item: PodcastSubscription, model: PodcastsViewModel) {
    val open = { PodcastsTabState.open(PodcastsPage.Show(PodcastShowRef.of(item))) }
    when (item) {
        is PodcastSubscription.Feed -> {
            val states by model.feeds.states.collectAsState()
            LaunchedEffect(item.url) { model.loadFeed(item.url) }
            val feed = (states[PodcastSubscription.feedKey(item.url)] as? PodcastFeedLoader.State.Loaded)?.feed
            PodcastShowRow(
                title = feed?.title?.takeIf { it.isNotBlank() } ?: PodcastFormat.host(item.url),
                subtitle = feed?.author ?: PodcastFormat.host(item.url),
                art = feed?.imageUrl?.let(PodcastDiscoveryIndex::httpUrl),
                onClick = open,
            )
        }
        is PodcastSubscription.Show -> {
            val fetched by model.nostrShows.shows.collectAsState()
            val discovered by model.discovery.result.collectAsState()
            LaunchedEffect(item.pubkey) { if (model.nostrShows.show(item.pubkey) == null) model.loadShow(item.pubkey) }
            val show = discovered.shows.firstOrNull { it.pubkey == item.pubkey && it.episodes.isNotEmpty() } ?: fetched[item.pubkey]
            PodcastShowRow(
                title = show?.title ?: "Podcast on Nostr",
                subtitle = show?.let { "${it.episodes.size} episodes" } ?: "Nostr show",
                art = show?.imageUrl?.let(PodcastDiscoveryIndex::httpUrl),
                badge = "Nostr",
                onClick = open,
            )
        }
    }
}
