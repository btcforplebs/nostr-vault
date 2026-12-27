package com.nostrvault.ui.screens.podcasts.publish

import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.podcast.EpisodeAttempt
import com.nostrvault.data.podcast.PodcastEventBuilder
import com.nostrvault.data.podcast.ShowPublishFlow
import com.nostrvault.service.audio.PublishedAudio
import com.nostrvault.ui.components.DiscardGuard
import com.nostrvault.ui.components.DiscardOnBack
import com.nostrvault.ui.components.DiscardPrompt
import com.nostrvault.ui.components.rememberDiscardGuard
import com.nostrvault.ui.screens.audio.publish.AudioUploadRows
import com.nostrvault.ui.screens.audio.publish.PublishCoverPicker
import com.nostrvault.ui.screens.music.MusicBackButton
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import kotlinx.coroutines.launch
import java.io.File

/**
 * New episode for one of your shows (F4 P2-D): pick an audio file, it goes to every public server in your list (rows
 * per server), then title, notes and art are signed as a kind 54 by the show key (or by you, for an "as me" show).
 * Publish waits until one public server has the file. Apple twin `PodcastNewEpisodeView.swift`.
 */
@Composable
fun PodcastNewEpisodePage(show: String, model: PodcastPublishViewModel, onBack: () -> Unit) {
    val scope = rememberCoroutineScope()
    val upload = remember { model.newUpload() }
    // One per form, so trying again never makes a second episode.
    val attempt = remember { EpisodeAttempt() }
    val guid = remember { PodcastEventBuilder.newGuid() }
    var title by remember { mutableStateOf("") }
    var about by remember { mutableStateOf("") }
    var notes by remember { mutableStateOf("") }
    var cover by remember { mutableStateOf("") }
    var file by remember { mutableStateOf<File?>(null) }
    var audio by remember { mutableStateOf<PublishedAudio?>(null) }
    var busy by remember { mutableStateOf(false) }
    var publishing by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var done by remember { mutableStateOf(false) }
    val guard = rememberDiscardGuard()
    // A file on its way up counts too: leaving stops it.
    val changed = !done && (busy || file != null || DiscardGuard.filledIn(title, about, notes, cover))
    SideEffect { guard.changed = changed }
    DiscardOnBack(guard, onBack)
    DiscardPrompt(guard, "episode")
    // It is on its way out: too late to discard, and the answer comes here.
    BackHandler(enabled = publishing) {}
    // However the page closes, the copied file goes.
    DisposableEffect(Unit) { onDispose { file?.delete() } }

    val pick = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri ->
        if (uri == null) return@rememberLauncherForActivityResult
        error = null
        audio = null
        busy = true
        scope.launch {
            val copied = model.copyAudio(uri)
            if (copied == null) {
                busy = false
                error = "That file type can't be published as an episode."
                return@launch
            }
            file?.delete()
            file = copied.first
            try {
                audio = upload.publish(copied.first, copied.second, model.servers)
            } catch (e: Exception) {
                if (e is kotlinx.coroutines.CancellationException) throw e
                error = e.message ?: "No public server took the file. Try again."
            } finally {
                busy = false
            }
        }
    }

    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        MusicBackButton(onBack = { if (!publishing) guard.leave(onBack) })
        Text("New episode", color = PrimaryText, fontSize = 22.sp, fontWeight = FontWeight.Bold)
        if (done) {
            Text("✓ Episode is out.", color = PrimaryText, fontSize = 15.sp)
            Button(onClick = onBack) { Text("Back to the show") }
        } else {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                OutlinedButton(onClick = { pick.launch("audio/*") }, enabled = !busy) {
                    Text(if (file == null) "Choose audio file" else "Change file")
                }
                if (busy && audio == null) CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
            }
            AudioUploadRows(upload)
            Field(title, "Episode title") { title = it }
            Field(about, "Short description") { about = it }
            Field(notes, "Show notes (markdown)", single = false) { notes = it }
            PublishCoverPicker(cover, { cover = it }, model)
            val problem = ShowPublishFlow.episodeProblem(title, file != null, audio != null)
            Button(enabled = problem == null && !busy, onClick = {
                val a = audio ?: return@Button
                val episode = PodcastEventBuilder.Episode(
                    title = title.trim(), description = about, notes = notes, image = cover.ifEmpty { null }, audio = a,
                    publishedAt = System.currentTimeMillis() / 1000, guid = guid,
                )
                busy = true
                publishing = true
                error = null
                scope.launch {
                    try {
                        model.publisher.publishEpisode(episode, show, model.owner, attempt)
                        file?.delete()
                        done = true
                        model.loader.load(show, force = true)
                    } catch (e: Exception) {
                        if (e is kotlinx.coroutines.CancellationException) throw e
                        error = publishMessage(e)
                    } finally {
                        publishing = false
                        busy = false
                    }
                }
            }) { Text(if (publishing) "Publishing…" else "Publish episode") }
            if (problem != null && (file != null || title.isNotEmpty())) Text(problem, color = SecondaryText, fontSize = 12.sp)
        }
        error?.let { Text("⚠ $it", color = SecondaryText, fontSize = 13.sp) }
    }
}
