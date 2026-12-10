package com.nostrvault.ui.screens

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGesturesAfterLongPress
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.ArrowForward
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.zIndex
import com.nostrvault.ui.theme.*
import kotlin.math.abs
import kotlin.math.roundToInt

/** Gap between tiles in the organizer strip. */
private val TileGap = 8.dp

/**
 * The tile size for a strip [width] wide: as big as lets [MAX_ATTACHMENTS]
 * tiles fit without scrolling, between 80 and 112 dp (112 on a tablet).
 */
internal fun organizerTileSize(width: Dp): Dp =
    ((width - TileGap * (MAX_ATTACHMENTS - 1)) / MAX_ATTACHMENTS).coerceIn(80.dp, 112.dp)

/**
 * Where a tile dragged from [from] by [offsetPx] lands, with tiles [stepPx]
 * apart (tile plus gap), among [count].
 */
internal fun dragTarget(from: Int, offsetPx: Float, stepPx: Float, count: Int): Int =
    if (stepPx <= 0f || count <= 0) from
    else (from + (offsetPx / stepPx).roundToInt()).coerceIn(0, count - 1)

/** What a screen reader calls tile [index] of [count]. */
internal fun tileLabel(attachment: Attachment, index: Int, count: Int): String {
    val kind = when {
        attachment.mimeType.startsWith("audio/") -> "Audio"
        attachment.isVideo || attachment.mimeType.startsWith("video/") -> "Video"
        else -> "Photo"
    }
    return "$kind ${index + 1} of $count"
}

/**
 * The composer's media organizer: every attached item in post order. Video
 * and audio play in their tile, one at a time; long-press and drag a tile to
 * reorder (a long press without a drag opens Move left / Move right /
 * Remove, which screen readers also get as actions); ✕ removes. The note
 * posts in the order shown ([ComposeNoteDraft.move]).
 */
@Composable
internal fun AttachmentGrid(
    attachments: List<Attachment>,
    /** Each attachment's upload, which starts when it is picked; a ring shows while it runs. */
    uploads: Map<String, ComposeNoteUpload> = emptyMap(),
    onRemove: (String) -> Unit,
    /** Move the tile at the first index to the second (both in post order). */
    onMove: (Int, Int) -> Unit,
    modifier: Modifier = Modifier
) {
    // The one tile playing, by attachment id; null when none.
    var playingId by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(attachments) { if (attachments.none { it.id == playingId }) playingId = null }
    var draggingId by remember { mutableStateOf<String?>(null) }
    var dragOffset by remember { mutableFloatStateOf(0f) }
    var menuFor by remember { mutableStateOf<String?>(null) }
    val haptics = LocalHapticFeedback.current
    val current by rememberUpdatedState(attachments)
    val move by rememberUpdatedState(onMove)

    Column(modifier = modifier) {
    BoxWithConstraints(Modifier.fillMaxWidth()) {
    val tile = organizerTileSize(maxWidth)
    val stepPx = with(LocalDensity.current) { (tile + TileGap).toPx() }
    val slopPx = with(LocalDensity.current) { 12.dp.toPx() }
    val from = attachments.indexOfFirst { it.id == draggingId }
    val target = if (from >= 0) dragTarget(from, dragOffset, stepPx, attachments.size) else -1
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .horizontalScroll(rememberScrollState(), enabled = draggingId == null),
        horizontalArrangement = Arrangement.spacedBy(TileGap)
    ) {
        attachments.forEachIndexed { index, attachment ->
            key(attachment.id) {
            val dragging = attachment.id == draggingId
            // The others slide aside to show where the dragged tile lands.
            val shift = when {
                from < 0 || dragging -> 0f
                index in (from + 1)..target -> -stepPx
                index in target until from -> stepPx
                else -> 0f
            }
            val slide by animateFloatAsState(shift, label = "tileSlide")
            val count = attachments.size
            val moveLeft = { if (index > 0) { playingId = null; onMove(index, index - 1) } }
            val moveRight = { if (index < count - 1) { playingId = null; onMove(index, index + 1) } }
            Box(
                modifier = Modifier
                    .size(tile)
                    .zIndex(if (dragging) 1f else 0f)
                    .graphicsLayer {
                        translationX = if (dragging) dragOffset else slide
                        val s = if (dragging) 1.06f else 1f
                        scaleX = s
                        scaleY = s
                        shadowElevation = if (dragging) 12f else 0f
                        shape = RoundedCornerShape(10.dp)
                        clip = true
                    }
                    .semantics {
                        contentDescription = tileLabel(attachment, index, count)
                        customActions = buildList {
                            if (index > 0) add(CustomAccessibilityAction("Move left") { moveLeft(); true })
                            if (index < count - 1) add(CustomAccessibilityAction("Move right") { moveRight(); true })
                            add(CustomAccessibilityAction("Remove") { onRemove(attachment.id); true })
                        }
                    }
                    .pointerInput(attachment.id, stepPx) {
                        detectDragGesturesAfterLongPress(
                            onDragStart = {
                                haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                                playingId = null
                                draggingId = attachment.id
                                dragOffset = 0f
                            },
                            onDrag = { change, amount ->
                                change.consume()
                                dragOffset += amount.x
                            },
                            onDragEnd = {
                                val list = current
                                val at = list.indexOfFirst { it.id == attachment.id }
                                val offset = dragOffset
                                draggingId = null
                                dragOffset = 0f
                                if (at < 0) return@detectDragGesturesAfterLongPress
                                // Held without moving: the menu, as a long press does elsewhere.
                                if (abs(offset) < slopPx) { menuFor = attachment.id; return@detectDragGesturesAfterLongPress }
                                val to = dragTarget(at, offset, stepPx, list.size)
                                if (to != at) move(at, to)
                            },
                            onDragCancel = {
                                draggingId = null
                                dragOffset = 0f
                            },
                        )
                    }
                    .clip(RoundedCornerShape(10.dp))
                    .then(
                        if (attachment.playsInline) Modifier.clickable {
                            // The up that ends a long press (menu or drag) is not a tap.
                            if (draggingId != null) return@clickable
                            playingId = if (playingId == attachment.id) null else attachment.id
                        } else Modifier
                    )
            ) {
                AttachmentTilePlayer(
                    attachment = attachment,
                    playing = playingId == attachment.id,
                    onPlayingChange = { on ->
                        playingId = if (on) attachment.id else playingId.takeUnless { it == attachment.id }
                    },
                )

                if (playingId != attachment.id) UploadRing(uploads[attachment.id], attachment.hostedUrl != null)

                // Remove button: a 24 dp dot in a 36 dp touch area (IconButton's own
                // 48 dp minimum drew its dark circle over a quarter of the tile).
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .align(Alignment.TopEnd)
                        .size(36.dp)
                        .clickable(role = Role.Button, onClickLabel = "Remove") { onRemove(attachment.id) }
                        .padding(6.dp)
                        .background(Color.Black.copy(alpha = 0.6f), CircleShape)
                ) {
                    Icon(
                        imageVector = Icons.Default.Close,
                        contentDescription = "Remove",
                        tint = Color.White,
                        modifier = Modifier.size(16.dp)
                    )
                }

                // Its place in the post, where the ALT chip was.
                Text(
                    text = "${index + 1}",
                    fontSize = 11.sp,
                    fontWeight = FontWeight.Bold,
                    color = Color.White,
                    modifier = Modifier
                        .align(Alignment.TopStart)
                        .padding(6.dp)
                        .background(Color.Black.copy(alpha = 0.6f), CircleShape)
                        .padding(horizontal = 7.dp, vertical = 2.dp),
                )

                DropdownMenu(expanded = menuFor == attachment.id, onDismissRequest = { menuFor = null }) {
                    if (index > 0) DropdownMenuItem(
                        text = { Text("Move left") },
                        leadingIcon = { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = null) },
                        onClick = { menuFor = null; moveLeft() },
                    )
                    if (index < count - 1) DropdownMenuItem(
                        text = { Text("Move right") },
                        leadingIcon = { Icon(Icons.AutoMirrored.Filled.ArrowForward, contentDescription = null) },
                        onClick = { menuFor = null; moveRight() },
                    )
                    DropdownMenuItem(
                        text = { Text("Remove") },
                        leadingIcon = { Icon(Icons.Default.Close, contentDescription = null) },
                        onClick = { menuFor = null; onRemove(attachment.id) },
                    )
                }
            }
            }
        }
    }
    }
    CompressingLine(uploads)
    }
}

/** "Compressing video… 40%" under the thumbnails while a picked video is made smaller. */
@Composable
private fun CompressingLine(uploads: Map<String, ComposeNoteUpload>) {
    val p = uploads.values.filterIsInstance<ComposeNoteUpload.Compressing>().firstOrNull() ?: return
    Text(
        text = compressingText(p.progress),
        color = SecondaryText,
        fontSize = 13.sp,
        fontWeight = FontWeight.Medium,
        modifier = Modifier.padding(top = 6.dp),
    )
}

internal fun compressingText(progress: Float) = "Compressing video… ${(progress.coerceIn(0f, 1f) * 100).toInt()}%"

/** The upload's progress over the thumbnail; a phone once it is saved here only, a warning if it failed. */
@Composable
private fun BoxScope.UploadRing(upload: ComposeNoteUpload?, alreadyHosted: Boolean) {
    // Up on a server: nothing over the picture.
    if (alreadyHosted || (upload is ComposeNoteUpload.Done && upload.media.url != null)) return
    val label = when (upload) {
        null, ComposeNoteUpload.Waiting -> "Waiting to upload"
        is ComposeNoteUpload.Compressing -> compressingText(upload.progress)
        is ComposeNoteUpload.Sending -> "Uploading, ${(upload.progress * 100).toInt()} percent"
        is ComposeNoteUpload.Done -> "Saved on this device, posts when a server answers"
        is ComposeNoteUpload.Failed -> "Upload failed, Post tries again"
    }
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .fillMaxSize()
            .background(Color.Black.copy(alpha = 0.35f))
            .semantics { contentDescription = label },
    ) {
        when (upload) {
            is ComposeNoteUpload.Sending -> CircularProgressIndicator(
                progress = { upload.progress.coerceIn(0.02f, 1f) },
                color = Color.White,
                trackColor = Color.White.copy(alpha = 0.3f),
                strokeWidth = 3.dp,
                modifier = Modifier.size(30.dp),
            )
            is ComposeNoteUpload.Compressing -> CircularProgressIndicator(
                progress = { upload.progress.coerceIn(0.02f, 1f) },
                color = Color.White.copy(alpha = 0.7f),
                trackColor = Color.White.copy(alpha = 0.2f),
                strokeWidth = 3.dp,
                modifier = Modifier.size(30.dp),
            )
            is ComposeNoteUpload.Failed -> Icon(Icons.Default.ErrorOutline, contentDescription = null, tint = Color.White, modifier = Modifier.size(26.dp))
            is ComposeNoteUpload.Done -> Icon(Icons.Default.PhoneAndroid, contentDescription = null, tint = Color.White, modifier = Modifier.size(22.dp))
            else -> CircularProgressIndicator(color = Color.White, trackColor = Color.White.copy(alpha = 0.3f), strokeWidth = 3.dp, modifier = Modifier.size(30.dp))
        }
    }
}
