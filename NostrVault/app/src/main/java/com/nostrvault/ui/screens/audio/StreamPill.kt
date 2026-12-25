package com.nostrvault.ui.screens.audio

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.Send
import androidx.compose.material.icons.filled.Bolt
import androidx.compose.material.icons.filled.FlashOff
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.ViewModel
import com.nostrvault.data.podcast.PodcastFeedLoader
import com.nostrvault.data.podcast.PodcastNostrShowLoader
import com.nostrvault.data.podcast.PodcastShowRef
import com.nostrvault.service.NostrService
import com.nostrvault.service.audio.BoostSender
import com.nostrvault.service.audio.ValueStreamService
import com.nostrvault.service.music.MusicPlayer
import com.nostrvault.service.music.PlayerTrack
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.SecondaryText
import dagger.hilt.android.lifecycle.HiltViewModel
import javax.inject.Inject

@HiltViewModel
class StreamPillViewModel @Inject constructor(
    val stream: ValueStreamService,
    val sender: BoostSender,
    val nostr: NostrService,
    val feeds: PodcastFeedLoader,
    val shows: PodcastNostrShowLoader,
) : ViewModel()

/** What a player sheet was opened on: it keeps to [item] when the player goes on to the next one. */
internal data class OpenedOn<T>(val item: T, val positionMs: Long = 0)

private val Orange = Color(0xFFF7931A)

/**
 * The player's streaming-sats row (F4 design §4d-§4e): the ⚡ pill ("⚡ 10/min · 140 today") turns streaming off and on
 * for this episode, and Boost opens [BoostSheet]. The pill shows only while streaming is on in Settings; Boost shows
 * while someone here takes sats. Under them, why streaming isn't paying (a cap, keysend-only recipients). Podcasts and
 * Nostr songs only. Apple twin `Views/Audio/StreamPill.swift`.
 */
@Composable
fun StreamPill(track: PlayerTrack, shown: Boolean = true, model: StreamPillViewModel = hiltViewModel()) {
    val stream = model.stream
    val settings by stream.settings.collectAsState()
    val ledger by stream.ledger.collectAsState()
    val paused by stream.pausedEpisodes.collectAsState()
    val note by stream.note.collectAsState()
    // Read so the recipients refresh as feeds, shows and profiles arrive.
    val feedStates by model.feeds.states.collectAsState()
    val shows by model.shows.shows.collectAsState()
    val profiles by model.nostr.profiles.collectAsState()
    // The song Boost was tapped on, and where it was then. The player may move on while the sheet is open.
    var boosting by remember { mutableStateOf<OpenedOn<PlayerTrack>?>(null) }
    boosting?.let { opened ->
        val to = remember(opened.item, feedStates, shows, profiles) { stream.recipients(opened.item) }
        BoostSheet(
            track = opened.item, show = to.first, recipients = to.second,
            seconds = opened.positionMs / 1000.0, model = model, onDismiss = { boosting = null },
        )
    }
    if (!shown || (track.podcast == null && ValueStreamService.songAuthor(track) == null)) return
    val who = remember(track.id, feedStates, shows, profiles) { stream.recipients(track) }

    LaunchedEffect(track.id) {
        val keys = buildList {
            (track.podcast?.show as? PodcastShowRef.Nostr)?.let { addAll(model.shows.show(it.pubkey)?.hosts.orEmpty()) }
            ValueStreamService.songAuthor(track)?.let { add(it) }
        }
        if (keys.isNotEmpty()) model.nostr.fetchMissingProfiles(keys)
    }

    val payable = who.second.any { it.payable }
    val isPaused = stream.pausedKey(track.id) in paused
    Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp), modifier = Modifier.fillMaxWidth()) {
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            if (settings.enabled && payable) {
                val today = ledger.paidPerDay[com.nostrvault.service.audio.ValueStreamLedger.day(ValueStreamService.now())] ?: 0
                val tint = if (isPaused) SecondaryText else Orange
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(5.dp),
                    modifier = Modifier
                        .background(tint.copy(alpha = 0.15f), CircleShape)
                        .clickable { stream.setEpisodePaused(track.id, !isPaused) }
                        .padding(horizontal = 14.dp, vertical = 8.dp)
                        .semantics {
                            contentDescription = if (isPaused) {
                                "Streaming sats off for this episode. Tap to turn it back on."
                            } else {
                                "Streaming ${settings.satsPerMinute} sats a minute, $today sats paid today. Tap to turn it off for this episode."
                            }
                        },
                ) {
                    Icon(if (isPaused) Icons.Filled.FlashOff else Icons.Filled.Bolt, null, tint = tint, modifier = Modifier.size(16.dp))
                    Text(
                        if (isPaused) "Streaming off" else "${settings.satsPerMinute}/min · $today today",
                        color = tint, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, maxLines = 1,
                    )
                }
            }
            if (payable) {
                val accent = LocalNostrVaultColors.current.primary
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(5.dp),
                    modifier = Modifier
                        .background(accent.copy(alpha = 0.15f), CircleShape)
                        .clickable { boosting = OpenedOn(track, MusicPlayer.positionMs.value) }
                        .padding(horizontal = 14.dp, vertical = 8.dp),
                ) {
                    Icon(Icons.AutoMirrored.Filled.Send, null, tint = accent, modifier = Modifier.size(16.dp))
                    Text("Boost", color = accent, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
                }
            }
        }
        if (settings.enabled) note?.let { Text(it, color = SecondaryText, fontSize = 12.sp, textAlign = TextAlign.Center) }
    }
}
