package com.nostrvault.ui.components

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Forward10
import androidx.compose.material.icons.filled.Replay10
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.ui.theme.Motion
import com.nostrvault.ui.theme.NostrVaultIcons

/**
 * The full-screen video player's bottom rail, as on the iOS VideoControlBar:
 * play/pause · elapsed · scrubber · duration, then the caller's [trailing]
 * buttons (mute, Minimize, PiP). A soft scrim sits behind it so white controls
 * read on bright footage.
 */
@Composable
internal fun VideoControlRail(
    visible: Boolean,
    isPlaying: Boolean,
    positionMs: Long,
    durationMs: Long,
    progress: Float,
    onPlayPause: () -> Unit,
    onSeekStart: () -> Unit,
    onSeek: (Float) -> Unit,
    onSeekEnd: () -> Unit,
    modifier: Modifier = Modifier,
    /** Jumps and speed above the scrubber; null for a live stream. */
    extras: VideoRailExtras? = null,
    trailing: @Composable RowScope.() -> Unit = {},
) {
    AnimatedVisibility(
        visible = visible,
        enter = fadeIn(Motion.fade()),
        exit = fadeOut(Motion.fade()),
        modifier = modifier,
    ) {
        Box(modifier = Modifier.fillMaxWidth()) {
            // Soft scrim so white controls read on bright footage
            Box(
                modifier = Modifier
                    .matchParentSize()
                    .background(
                        Brush.verticalGradient(
                            listOf(Color.Transparent, Color.Black.copy(alpha = 0.55f)),
                        ),
                    ),
            )

            Column(Modifier.fillMaxWidth().navigationBarsPadding()) {
                if (extras != null) VideoJumpRow(extras)
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 8.dp, vertical = 6.dp),
                ) {
                    IconButton(
                        onClick = onPlayPause,
                        modifier = Modifier.size(40.dp),
                    ) {
                        Icon(
                            imageVector = if (isPlaying) NostrVaultIcons.PauseIcon
                                          else NostrVaultIcons.PlayArrow,
                            contentDescription = if (isPlaying) "Pause" else "Play",
                            tint = Color.White,
                            modifier = Modifier.size(24.dp),
                        )
                    }

                    Text(
                        text = formatPlayerTime(positionMs),
                        color = Color.White.copy(alpha = 0.85f),
                        fontSize = 12.sp,
                        fontFamily = FontFamily.Monospace,
                    )

                    ThinSeekBar(
                        progress = progress,
                        onSeekStart = onSeekStart,
                        onSeek = onSeek,
                        onSeekEnd = onSeekEnd,
                        modifier = Modifier
                            .weight(1f)
                            .padding(horizontal = 6.dp),
                    )

                    Text(
                        text = formatPlayerTime(durationMs),
                        color = Color.White.copy(alpha = 0.85f),
                        fontSize = 12.sp,
                        fontFamily = FontFamily.Monospace,
                    )

                    trailing()
                }
            }
        }
    }
}

/** What the rail's jump row drives: the player's speed and its 10 s jumps. */
internal class VideoRailExtras(
    val speed: Float,
    val onJump: (forward: Boolean) -> Unit,
    val onSpeed: (Float) -> Unit,
    /** The speed list opened or closed: the rail must not hide under an open list. */
    val onMenu: (open: Boolean) -> Unit = {},
)

/**
 * The row above the scrubber, as iOS VideoExtraControls: back 10 s, forward
 * 10 s, and a speed chip that opens the speed list. A live stream has none.
 */
@Composable
private fun VideoJumpRow(extras: VideoRailExtras) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
        modifier = Modifier.fillMaxWidth().padding(horizontal = 8.dp),
    ) {
        IconButton(onClick = { extras.onJump(false) }, modifier = Modifier.size(40.dp)) {
            Icon(Icons.Filled.Replay10, contentDescription = "Back 10 seconds", tint = Color.White, modifier = Modifier.size(24.dp))
        }
        IconButton(onClick = { extras.onJump(true) }, modifier = Modifier.size(40.dp)) {
            Icon(Icons.Filled.Forward10, contentDescription = "Forward 10 seconds", tint = Color.White, modifier = Modifier.size(24.dp))
        }
        Spacer(Modifier.weight(1f))
        VideoSpeedChip(extras.speed, extras.onSpeed, extras.onMenu)
    }
}

/** The speed chip: shows the rate, a tap opens the list with the current one ticked. */
@Composable
private fun VideoSpeedChip(speed: Float, onSpeed: (Float) -> Unit, onMenu: (Boolean) -> Unit) {
    var open by remember { mutableStateOf(false) }
    LaunchedEffect(open) { onMenu(open) }
    val label = VideoPlayerControls.speedLabel(speed)
    Box {
        Text(
            text = label,
            color = Color.White,
            fontSize = 13.sp,
            fontWeight = FontWeight.SemiBold,
            modifier = Modifier
                .background(Color.White.copy(alpha = if (speed == 1f) 0.12f else 0.28f), RoundedCornerShape(50))
                .clickable { open = true }
                .padding(horizontal = 12.dp, vertical = 6.dp)
                .semantics { contentDescription = "Speed"; stateDescription = label },
        )
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            VideoPlayerControls.speeds.forEach { s ->
                DropdownMenuItem(
                    text = { Text(VideoPlayerControls.speedLabel(s)) },
                    trailingIcon = if (s == speed) { { Icon(Icons.Filled.Check, contentDescription = "Current speed") } } else null,
                    onClick = {
                        open = false
                        onSpeed(s)
                    },
                )
            }
        }
    }
}

/**
 * Hairline capsule scrubber — 3dp track that thickens to 6dp under a drag,
 * matching the iOS VideoScrubber. Tap or drag anywhere on its (tall) hit
 * area to seek.
 */
@Composable
internal fun ThinSeekBar(
    progress: Float,
    onSeekStart: () -> Unit,
    onSeek: (Float) -> Unit,
    onSeekEnd: () -> Unit,
    modifier: Modifier = Modifier,
) {
    var dragging by remember { mutableStateOf(false) }
    val trackHeight by animateDpAsState(
        targetValue = if (dragging) 6.dp else 3.dp,
        animationSpec = Motion.control(),
        label = "seekbar-height",
    )

    BoxWithConstraints(
        contentAlignment = Alignment.CenterStart,
        modifier = modifier
            .height(32.dp)
            .pointerInput(Unit) {
                detectTapGestures { offset ->
                    onSeekStart()
                    onSeek((offset.x / size.width).coerceIn(0f, 1f))
                    onSeekEnd()
                }
            }
            .pointerInput(Unit) {
                detectHorizontalDragGestures(
                    onDragStart = { offset ->
                        dragging = true
                        onSeekStart()
                        onSeek((offset.x / size.width).coerceIn(0f, 1f))
                    },
                    onDragEnd = {
                        dragging = false
                        onSeekEnd()
                    },
                    onDragCancel = {
                        dragging = false
                        onSeekEnd()
                    },
                ) { change, _ ->
                    change.consume()
                    onSeek((change.position.x / size.width).coerceIn(0f, 1f))
                }
            },
    ) {
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(trackHeight)
                .background(Color.White.copy(alpha = 0.3f), RoundedCornerShape(50)),
        )
        Box(
            modifier = Modifier
                .width(maxWidth * progress.coerceIn(0f, 1f))
                .height(trackHeight)
                .background(Color.White.copy(alpha = 0.85f), RoundedCornerShape(50)),
        )
    }
}

internal fun formatPlayerTime(ms: Long): String {
    if (ms <= 0) return "0:00"
    val totalSeconds = ms / 1000
    return "%d:%02d".format(totalSeconds / 60, totalSeconds % 60)
}
