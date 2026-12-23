package com.nostrvault.ui.screens.audio

import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.Comment
import androidx.compose.material3.AssistChip
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.nostrvault.data.audio.AudioCommentTarget
import com.nostrvault.data.podcast.PodcastId
import com.nostrvault.service.audio.AudioSource
import com.nostrvault.service.music.PlayerTrack

/**
 * A "Comments" chip that opens [AudioCommentsView] in a sheet, for the player (Audio plan B7). Shows nothing for an
 * item with no address to comment on (a Wavlake catalog song, a live stream, a web page). iOS: AudioCommentsButton.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AudioCommentsButton(target: AudioCommentTarget?) {
    // The song Comments was tapped on: the player may move on while someone types.
    var opened by remember { mutableStateOf<OpenedOn<AudioCommentTarget>?>(null) }
    opened?.let {
        ModalBottomSheet(onDismissRequest = { opened = null }) {
            AudioCommentsView(
                it.item,
                Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 16.dp).navigationBarsPadding(),
            )
        }
    }
    target ?: return
    AssistChip(
        onClick = { opened = OpenedOn(target) },
        label = { Text("Comments") },
        leadingIcon = { Icon(Icons.AutoMirrored.Filled.Comment, null) },
    )
}

/** The player's item, when it has something comments can point at. */
fun audioCommentTarget(track: PlayerTrack): AudioCommentTarget? = when (val s = track.source) {
    is AudioSource.NostrTrack -> AudioCommentTarget.track(s.address)
    // The episode's own guid and web page when the player knows its show; an episode with no guid has nothing to point at.
    is AudioSource.Episode -> when (val p = track.podcast) {
        null -> s.guid.takeIf { it.isNotEmpty() }?.let { AudioCommentTarget.Podcast(PodcastId.Episode(it), null) }
        else -> p.podcastId?.let { AudioCommentTarget.Podcast(it, p.link) }
    }
    else -> null
}
