package com.nostrvault.ui.screens.podcasts

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.podcast.PodcastShowRef
import com.nostrvault.ui.screens.music.CollectionTile
import com.nostrvault.ui.theme.Ink
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText

private val TILE = PODCAST_SHELF_TILE

/**
 * "Your shows": your subscriptions as one sideways shelf of covers, as Music's
 * Your artists, then a + tile for an RSS link. "Share my shows" lives in
 * Settings → Privacy (Logen 2026-12-01). Apple twin: PodcastMyShowsStrip.swift.
 */
@Composable
fun PodcastMyShowsStrip(shows: List<PodcastsMyShow>, unreadable: Boolean, searching: Boolean) {
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        if (shows.isEmpty() && !searching) {
            Text("Subscribe from any show's page.", color = SecondaryText, fontSize = 13.sp)
        }
        LazyRow(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            items(shows, key = { it.key }) { show ->
                CollectionTile(
                    title = show.title,
                    subtitle = if (show.isNostr) "Nostr" else show.author ?: "",
                    art = show.art, shape = RoundedCornerShape(10.dp), size = TILE,
                ) { PodcastsTabState.open(PodcastsPage.Show(PodcastShowRef.of(show.item))) }
            }
            if (!searching) item(key = "add") {
                Column(Modifier.width(TILE).clickable(role = Role.Button, onClickLabel = "Add RSS link") { PodcastsTabState.open(PodcastsPage.AddFeed) }) {
                    Box(Modifier.size(TILE).background(Ink.copy(alpha = 0.08f), RoundedCornerShape(10.dp)), contentAlignment = Alignment.Center) {
                        Icon(Icons.Filled.Add, contentDescription = null, tint = SecondaryText, modifier = Modifier.size(30.dp))
                    }
                    Text("Add", color = PrimaryText, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                    Text("RSS link", color = SecondaryText, fontSize = 11.sp)
                }
            }
        }
        if (unreadable) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Filled.Lock, contentDescription = null, tint = SecondaryText, modifier = Modifier.size(16.dp))
                Text(" Some of your shows are private and can't be opened on this device.", color = SecondaryText, fontSize = 13.sp)
            }
        }
    }
}
