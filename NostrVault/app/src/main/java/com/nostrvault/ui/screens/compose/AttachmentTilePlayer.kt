package com.nostrvault.ui.screens

import android.net.Uri
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.media3.common.MediaItem
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.ui.AspectRatioFrameLayout
import coil.compose.AsyncImage
import com.nostrvault.ui.components.VideoPlayerControls
import com.nostrvault.ui.components.VideoSurface
import com.nostrvault.ui.components.claimSound
import kotlinx.coroutines.delay

/** Whether a tile plays inline: video and audio do, a photo or GIF just shows. */
internal val Attachment.playsInline: Boolean
    get() = isVideo || mimeType.startsWith("video/") || mimeType.startsWith("audio/")

/**
 * One attachment's picture in the organizer strip, and for video or audio its
 * own small player: [playing] starts it in the tile with sound, from the
 * picked file before upload (or the hosted link for relay media). The strip
 * owns [playing] so only one tile plays at a time; the player is kept while
 * the tile is on screen, so a pause resumes where it stopped, and released
 * when the tile goes (removed, or the composer closed or posted).
 */
@Composable
internal fun AttachmentTilePlayer(
    attachment: Attachment,
    playing: Boolean,
    onPlayingChange: (Boolean) -> Unit,
    modifier: Modifier = Modifier,
) {
    val isAudio = attachment.mimeType.startsWith("audio/")
    // Started once: the player lives from the first play until the tile goes.
    var started by remember(attachment.id) { mutableStateOf(false) }
    LaunchedEffect(playing) { if (playing) started = true }

    Box(modifier.fillMaxSize()) {
        if ((started || playing) && attachment.playsInline) {
            TilePlayback(attachment, isAudio, playing, onPlayingChange)
        } else if (isAudio) {
            AudioThumbnail(iconSize = 32.dp)
        } else {
            AsyncImage(
                model = attachment.uri,
                contentDescription = null,
                modifier = Modifier.fillMaxSize(),
                contentScale = ContentScale.Crop,
            )
        }
        if (attachment.playsInline) {
            Icon(
                imageVector = if (playing) Icons.Default.Pause else Icons.Default.PlayArrow,
                contentDescription = null,
                tint = Color.White,
                // A corner, not the middle: the upload ring's state icon sits there.
                modifier = Modifier
                    .align(Alignment.BottomEnd)
                    .padding(6.dp)
                    .size(30.dp)
                    .background(Color.Black.copy(alpha = 0.55f), CircleShape)
                    .padding(5.dp),
            )
        }
    }
}

@Composable
private fun BoxScope.TilePlayback(
    attachment: Attachment,
    isAudio: Boolean,
    playing: Boolean,
    onPlayingChange: (Boolean) -> Unit,
) {
    val context = LocalContext.current
    val onChange by rememberUpdatedState(onPlayingChange)
    val player = remember(attachment.id) {
        ExoPlayer.Builder(context).build().apply {
            setMediaItem(MediaItem.fromUri(Uri.parse(attachment.uri.toString())))
            prepare()
        }
    }
    var positionMs by remember { mutableLongStateOf(0L) }
    var durationMs by remember { mutableLongStateOf(0L) }

    DisposableEffect(player) {
        val listener = object : Player.Listener {
            override fun onPlaybackStateChanged(state: Int) {
                if (state == Player.STATE_READY) durationMs = player.duration.coerceAtLeast(0L)
                // Played to the end: back to the start, stopped.
                if (state == Player.STATE_ENDED) {
                    player.seekTo(0)
                    positionMs = 0
                    onChange(false)
                }
            }

            // Lost audio focus (a call, another app) or headphones pulled: the
            // player paused itself, so the tile must show it as stopped too.
            override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
                if (!playWhenReady && reason != Player.PLAY_WHEN_READY_CHANGE_REASON_USER_REQUEST) onChange(false)
            }
        }
        player.addListener(listener)
        onDispose {
            player.removeListener(listener)
            player.release()
        }
    }

    // The strip says which tile plays; with sound it takes the app's audio (the mini player pauses).
    LaunchedEffect(playing) {
        player.claimSound(playing)
        player.playWhenReady = playing
    }

    // Off screen (app in the background) it stops, and stays stopped.
    val lifecycleOwner = androidx.lifecycle.compose.LocalLifecycleOwner.current
    DisposableEffect(player, lifecycleOwner) {
        val observer = androidx.lifecycle.LifecycleEventObserver { _, event ->
            // Pause here: Compose stops its frame clock at ON_STOP, so the
            // LaunchedEffect(playing) below would not run until the app is back.
            if (event == androidx.lifecycle.Lifecycle.Event.ON_STOP && player.playWhenReady) {
                player.pause()
                onChange(false)
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
    }

    LaunchedEffect(player, playing) {
        while (playing) {
            positionMs = player.currentPosition
            if (durationMs <= 0L) durationMs = player.duration.coerceAtLeast(0L)
            delay(200)
        }
    }

    if (isAudio) {
        AudioThumbnail(iconSize = 32.dp)
        Text(
            text = VideoPlayerControls.clock(positionMs),
            color = Color.White,
            fontSize = 11.sp,
            fontFamily = FontFamily.Monospace,
            modifier = Modifier
                .align(Alignment.BottomStart)
                .padding(bottom = 10.dp, start = 6.dp)
                .background(Color.Black.copy(alpha = 0.5f), CircleShape)
                .padding(horizontal = 5.dp, vertical = 1.dp),
        )
    } else {
        Box(Modifier.fillMaxSize().background(Color.Black))
        VideoSurface(player, Modifier.fillMaxSize(), resizeMode = AspectRatioFrameLayout.RESIZE_MODE_ZOOM)
    }
    if (durationMs > 0) {
        LinearProgressIndicator(
            progress = { (positionMs.toFloat() / durationMs).coerceIn(0f, 1f) },
            color = Color.White,
            trackColor = Color.White.copy(alpha = 0.3f),
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .fillMaxWidth()
                .height(3.dp),
        )
    }
}
