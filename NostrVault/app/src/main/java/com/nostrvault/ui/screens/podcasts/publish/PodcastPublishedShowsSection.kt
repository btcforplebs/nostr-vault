package com.nostrvault.ui.screens.podcasts.publish

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Mic
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.ui.screens.music.CollectionTile
import com.nostrvault.ui.screens.music.MusicSectionTitle
import com.nostrvault.ui.screens.podcasts.PODCAST_SHELF_TILE
import com.nostrvault.ui.screens.podcasts.PodcastsPage
import com.nostrvault.ui.screens.podcasts.PodcastsTabState
import com.nostrvault.ui.theme.Ink
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import kotlinx.coroutines.launch

/**
 * "Shows you publish": the active account's own NIP-F4 shows (the show keys this phone holds for it, plus the account
 * itself for an "as me" show) as covers, ending in "+ New show" (F4 P2-D). A show is managed from its own page.
 * "Restore show keys" reads the show key backups from your Vaults (this phone's and every HTTPS Desktop Vault's
 * `/private`), for a new phone. Apple twin `PodcastPublishedShowsSection.swift`.
 */
@Composable
fun PodcastPublishedShowsSection(searching: Boolean) {
    val model: PodcastPublishViewModel = hiltViewModel()
    val scope = rememberCoroutineScope()
    val account by model.activeAccount.collectAsState()
    val keys by model.ownShows.collectAsState()
    val shows by model.loader.shows.collectAsState()
    var restoring by remember { mutableStateOf(false) }
    var restoreLine by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(account) { model.refreshOwnShows() }
    if (searching && keys.isEmpty()) return

    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        MusicSectionTitle("Shows you publish")
        LazyRow(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            items(keys, key = { it }) { key ->
                val show = shows[key] ?: model.loader.show(key)
                val count = show?.episodes?.size ?: 0
                CollectionTile(
                    title = show?.title ?: "Your show",
                    subtitle = if (show == null) "Not published yet" else if (count == 1) "1 episode" else "$count episodes",
                    art = show?.imageUrl, shape = RoundedCornerShape(10.dp), size = PODCAST_SHELF_TILE,
                ) { PodcastsTabState.open(PodcastsPage.ManageShow(key)) }
            }
            if (!searching) item(key = "new-show") {
                Column(Modifier.width(PODCAST_SHELF_TILE).clickable(role = Role.Button, onClickLabel = "Start a new show") {
                    PodcastsTabState.open(PodcastsPage.NewShow)
                }) {
                    Box(Modifier.size(PODCAST_SHELF_TILE).background(Ink.copy(alpha = 0.08f), RoundedCornerShape(10.dp)), contentAlignment = Alignment.Center) {
                        Icon(Icons.Filled.Mic, contentDescription = null, tint = SecondaryText, modifier = Modifier.size(30.dp))
                    }
                    Text("New show", color = PrimaryText, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                    Text("On Nostr", color = SecondaryText, fontSize = 11.sp)
                }
            }
        }
        if (!searching) {
            TextButton(enabled = !restoring, onClick = {
                restoring = true
                scope.launch {
                    restoreLine = runCatching { model.restoreKeys() }.getOrElse { "Couldn't read your Vaults. Try again." }
                    restoring = false
                }
            }) { Text(if (restoring) "Looking in your Vaults…" else "Restore show keys from my Vaults") }
            restoreLine?.let { Text(it, color = SecondaryText, fontSize = 12.sp) }
        }
    }
}
