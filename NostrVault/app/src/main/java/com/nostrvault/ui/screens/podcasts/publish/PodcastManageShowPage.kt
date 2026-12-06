package com.nostrvault.ui.screens.podcasts.publish

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.OutlinedButton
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.podcast.PodcastEpisodeRef
import com.nostrvault.data.podcast.ShowPublishFlow
import com.nostrvault.ui.screens.music.Artwork
import com.nostrvault.ui.screens.music.MusicBackButton
import com.nostrvault.ui.screens.podcasts.PodcastEpisodeRow
import com.nostrvault.ui.screens.podcasts.PodcastsPage
import com.nostrvault.ui.screens.podcasts.PodcastsTabState
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import kotlinx.coroutines.launch

/**
 * One of your shows (F4 P2-D): its key's safety line, the "someone else is posting as this show" alarm (Tron S4), its
 * episodes, and New episode, Edit and Remove. Remove takes the show off your 10064/10164 only; the key is never
 * deleted here (Tron S6). Apple twin `PodcastManageShowPage.swift`.
 */
@Composable
fun PodcastManageShowPage(show: String, model: PodcastPublishViewModel, onBack: () -> Unit) {
    val scope = rememberCoroutineScope()
    val owner = model.owner
    val asMe = ShowPublishFlow.isAsMe(show, owner)
    val shows by model.loader.shows.collectAsState()
    val suspects by model.theft.suspects.collectAsState()
    val s = shows[show.lowercase()] ?: model.loader.show(show)
    val draft = remember(show, owner) { model.drafts.draft(show, owner) }
    var safe by remember { mutableStateOf(true) }
    var confirmRemove by remember { mutableStateOf(false) }
    var working by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf<String?>(null) }

    LaunchedEffect(show, owner) {
        safe = asMe || model.signer.state.isSafe(show, owner)
        model.loader.load(show, force = true)
        if (!asMe) model.theft.check(show)
    }

    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        MusicBackButton(onBack = onBack)
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Artwork(s?.imageUrl ?: draft?.image, 96.dp, RoundedCornerShape(12.dp))
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(s?.title ?: draft?.title ?: "Your show", color = PrimaryText, fontSize = 22.sp, fontWeight = FontWeight.Bold)
                val count = s?.episodes?.size ?: 0
                Text(if (s == null) "Not published yet" else if (count == 1) "1 episode" else "$count episodes", color = SecondaryText, fontSize = 13.sp)
            }
        }
        if (!asMe) {
            ShowPublishFlow.theftLine(suspects[show.lowercase()]?.size ?: 0, s?.title ?: "this show")?.let { line ->
                Text(
                    "⛔ $line", color = Color(0xFFC62828), fontSize = 13.sp, fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.fillMaxWidth().background(Color(0x1AC62828), RoundedCornerShape(10.dp)).padding(10.dp),
                )
            }
        }
        if (!safe) {
            Text("⚠ This show's key has no copy off this phone yet. Keep one before the show goes out.", color = PrimaryText, fontSize = 13.sp)
        }
        val published = s != null && s.title != null
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
            if (published) {
                Button(onClick = { PodcastsTabState.open(PodcastsPage.NewEpisode(show)) }, enabled = safe) { Text("New episode") }
            }
            OutlinedButton(onClick = { PodcastsTabState.open(PodcastsPage.EditShow(show)) }) {
                Text(if (published) "Edit" else "Finish setting up")
            }
            if (published) {
                TextButton(onClick = { confirmRemove = true }, enabled = !working) { Text("Remove") }
            }
        }
        val episodes = s?.episodes.orEmpty().sortedByDescending { it.published }.mapNotNull { PodcastEpisodeRef.of(it, s!!) }
        if (episodes.isNotEmpty()) {
            Text("Episodes", color = PrimaryText, fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
            for (episode in episodes) {
                PodcastEpisodeRow(episode) { PodcastsTabState.open(PodcastsPage.Episode(episode)) }
                HorizontalDivider()
            }
        }
        message?.let { Text(it, color = SecondaryText, fontSize = 13.sp) }
    }

    if (confirmRemove) {
        AlertDialog(
            onDismissRequest = { confirmRemove = false },
            title = { Text(ShowPublishFlow.REMOVE_TITLE) },
            text = { Text(if (asMe) ShowPublishFlow.REMOVE_AS_ME_BODY else ShowPublishFlow.REMOVE_BODY) },
            confirmButton = {
                TextButton(onClick = {
                    confirmRemove = false
                    working = true
                    message = null
                    scope.launch {
                        message = try {
                            model.publisher.removeShow(show, owner)
                            if (asMe) "Removed from your list." else "Removed from your list. The key is still on this phone."
                        } catch (e: Exception) {
                            if (e is kotlinx.coroutines.CancellationException) throw e
                            publishMessage(e)
                        } finally {
                            working = false
                        }
                    }
                }) { Text("Remove show", color = Color(0xFFC62828)) }
            },
            dismissButton = { TextButton(onClick = { confirmRemove = false }) { Text("Cancel") } },
        )
    }
}
