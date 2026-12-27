package com.nostrvault.ui.screens.audio.publish

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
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
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.data.audio.MusicTrackBuilder
import com.nostrvault.data.podcast.ShowPublishFlow
import com.nostrvault.service.audio.PublishedAudio
import com.nostrvault.ui.components.DiscardGuard
import com.nostrvault.ui.screens.podcasts.publish.Field
import com.nostrvault.ui.screens.podcasts.publish.PodcastPublishViewModel
import com.nostrvault.ui.screens.podcasts.publish.publishMessage
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import kotlinx.coroutines.launch
import java.io.File

/**
 * Publish a song as kind 36787 under your own account (F4 design §1c, call 5): pick an audio file, it goes to every
 * public server in your list, then title, artist, album and art go out with it. The Music tab's "From your follows"
 * reads the same tags. Apple twin `NewSongView.swift`.
 */
@Composable
fun NewSongPage(guard: DiscardGuard, onClose: () -> Unit) {
    val model: PodcastPublishViewModel = hiltViewModel()
    val scope = rememberCoroutineScope()
    val upload = remember { model.newUpload() }
    // One per form: trying again replaces a first try that did arrive.
    val songId = remember { MusicTrackBuilder.newD() }
    var title by remember { mutableStateOf("") }
    var artist by remember { mutableStateOf("") }
    var album by remember { mutableStateOf("") }
    var genre by remember { mutableStateOf("") }
    var notes by remember { mutableStateOf("") }
    var cover by remember { mutableStateOf("") }
    var splitRows by remember { mutableStateOf(listOf<com.nostrvault.data.audio.ZapSplits.DraftRow>()) }
    var file by remember { mutableStateOf<File?>(null) }
    var audio by remember { mutableStateOf<PublishedAudio?>(null) }
    var busy by remember { mutableStateOf(false) }
    var publishing by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var done by remember { mutableStateOf(false) }
    // A file on its way up counts too: closing stops it.
    val changed = !done && (busy || file != null || splitRows.isNotEmpty() || DiscardGuard.filledIn(title, artist, album, genre, notes, cover))
    SideEffect { guard.changed = changed }
    // However the sheet closes, the copied file goes.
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
                error = "That file type can't be published as a song."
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

    Column(
        Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("Publish a song", color = PrimaryText, fontSize = 22.sp, fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f))
            TextButton(onClick = { guard.leave(onClose) }, enabled = !publishing) { Text("Close") }
        }
        if (done) {
            Text("✓ Your song is out.", color = PrimaryText, fontSize = 15.sp)
        } else {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                OutlinedButton(onClick = { pick.launch("audio/*") }, enabled = !busy) {
                    Text(if (file == null) "Choose audio file" else "Change file")
                }
                if (busy && audio == null) CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
            }
            AudioUploadRows(upload)
            Field(title, "Title") { title = it }
            Field(artist, "Artist") { artist = it }
            Field(album, "Album (optional)") { album = it }
            Field(genre, "Genre (optional)") { genre = it }
            Field(notes, "Lyrics or notes (optional)", single = false) { notes = it }
            PublishCoverPicker(cover, { cover = it }, model)
            ZapSplitEditor(splitRows, model.owner) { splitRows = it }
            val (splits, splitProblem) = com.nostrvault.data.audio.ZapSplits.fromDraft(splitRows, com.nostrvault.relay.HavenBridge::decodeNpub)
            val problem = ShowPublishFlow.episodeProblem(title, file != null, audio != null, what = "song") ?: splitProblem
            Button(enabled = problem == null && !busy, onClick = {
                val a = audio ?: return@Button
                val song = MusicTrackBuilder.Song(
                    d = songId, title = title.trim(), artist = artist.trim().ifEmpty { null },
                    album = album.trim().ifEmpty { null }, image = cover.ifEmpty { null }, audio = a,
                    genres = genre.trim().takeIf { it.isNotEmpty() }?.let { listOf(it) }.orEmpty(), notes = notes,
                    zapSplits = splits,
                )
                busy = true
                publishing = true
                error = null
                scope.launch {
                    try {
                        model.publisher.publishSong(song, model.owner)
                        file?.delete()
                        done = true
                    } catch (e: Exception) {
                        if (e is kotlinx.coroutines.CancellationException) throw e
                        error = publishMessage(e)
                    } finally {
                        publishing = false
                        busy = false
                    }
                }
            }) { Text(if (publishing) "Publishing…" else "Publish song") }
            if (problem != null && (file != null || title.isNotEmpty())) Text(problem, color = SecondaryText, fontSize = 12.sp)
        }
        error?.let { Text("⚠ $it", color = SecondaryText, fontSize = 13.sp) }
    }
}
