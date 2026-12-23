package com.nostrvault.ui.components

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.PauseCircle
import androidx.compose.material.icons.filled.PlayCircle
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.service.DMFile
import com.nostrvault.service.music.LockedAudio
import com.nostrvault.service.music.MusicPlayer
import com.nostrvault.service.music.PlayerTrack
import com.nostrvault.ui.screens.dm.dmVideoSize
import com.nostrvault.ui.theme.BorderStrong
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.TertiaryGroupedBg

/**
 * An audio file linked in a message, on the app-wide player like one in a post
 * (AudioFileCard). Nothing of it loads before the tap, so the row can't say how
 * long it is.
 */
@Composable
internal fun MessageAudioRow(url: String) {
    if (DMFile.isFileLink(url)) return LockedAudioRow(url)
    val current by MusicPlayer.current.collectAsState()
    val playing by MusicPlayer.isPlaying.collectAsState()
    MessageAudioRowView(
        detail = MessageAudio.host(url),
        playing = playing && current?.id == url,
        onTap = {
            if (MusicPlayer.current.value?.id == url) MusicPlayer.togglePlayPause()
            else MusicPlayer.playTracks(listOf(MessageAudio.track(url)))
        },
    )
}

/** An encrypted one: play also fetches and opens it ([LockedAudio]). */
@Composable
private fun LockedAudioRow(link: String) {
    val context = LocalContext.current
    val id = remember(link) { LockedAudio.id(link) }
    val current by MusicPlayer.current.collectAsState()
    val playing by MusicPlayer.isPlaying.collectAsState()
    val opening by LockedAudio.app.opening.collectAsState()
    MessageAudioRowView(
        detail = remember(link, id, opening) { MessageAudio.lockedDetail(link, opening?.takeIf { it.id == id }) },
        playing = playing && current?.id == id,
        onTap = { LockedAudio.app.tap(context, link) },
    )
}

internal object MessageAudio {
    /** Its size when the sender gave one, or how opening it is going. */
    fun lockedDetail(link: String, opening: LockedAudio.Opening?): String = when {
        opening == null -> DMFile.parseFileLink(link)?.size?.let(::dmVideoSize) ?: "Encrypted"
        opening.failed -> "Couldn't load. Tap to try again"
        else -> MessageCardText.LOADING
    }

    fun host(url: String): String = url.substringAfter("://").substringBefore('/').substringAfterLast('@')

    /** The same id as the feed's card, so the two show the same song playing. Its file name stays off the lock screen. */
    fun track(url: String) =
        PlayerTrack(id = url, title = "Audio", artist = host(url), artworkUrl = null, audioUrl = url, durationSec = null)
}

/** [MessageAudioRow]'s drawing: one height, whatever it says. */
@Composable
internal fun MessageAudioRowView(detail: String, playing: Boolean, onTap: () -> Unit, modifier: Modifier = Modifier) {
    Surface(
        shape = RoundedCornerShape(8.dp),
        color = TertiaryGroupedBg,
        border = BorderStroke(1.dp, BorderStrong),
        modifier = modifier.fillMaxWidth(),
    ) {
        CardSpace(SHAPE, Modifier.tapNotHold(onTap).padding(10.dp), Alignment.CenterStart) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                MessagePlayIcon(playing)
                Spacer(Modifier.width(10.dp))
                Column {
                    CardText("Audio", SHAPE.lines[0], color = PrimaryText)
                    CardText(detail, SHAPE.lines[1], color = SecondaryText)
                }
            }
        }
    }
}

/** Play or pause, as large as a card's picture allows. */
@Composable
internal fun MessagePlayIcon(playing: Boolean) {
    Icon(
        if (playing) Icons.Filled.PauseCircle else Icons.Filled.PlayCircle,
        contentDescription = if (playing) "Pause" else "Play",
        tint = LocalNostrVaultColors.current.primary,
        modifier = Modifier.size(40.dp),
    )
}

private val SHAPE = CardShape(
    minHeight = 40.dp,
    spacing = 0.dp,
    lines = listOf(CardShape.Line(14.sp, 20.sp, FontWeight.SemiBold), CardShape.Line(12.sp, 16.sp)),
)
