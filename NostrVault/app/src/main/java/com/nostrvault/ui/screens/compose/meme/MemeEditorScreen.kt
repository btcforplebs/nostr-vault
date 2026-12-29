package com.nostrvault.ui.screens.compose.meme

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.SecondaryText
import kotlinx.coroutines.delay

/** The editor's state that the top bar's Attach needs. */
class MemeEditorState {
    var picture by mutableStateOf<MemePicture?>(null)
    var boxes by mutableStateOf<List<MemeTextBox>>(emptyList())
    /** The empty boxes the editor opened with. */
    var opened by mutableStateOf<List<MemeTextBox>>(emptyList())
    /** A caption typed, or a box added, moved, resized or deleted. */
    val changed: Boolean get() = boxes != opened
    var exporting by mutableStateOf(false)
    var error by mutableStateOf<String?>(null)
    val canAttach: Boolean get() = picture != null && !exporting && boxes.any { it.hasText }
}

/**
 * Writes captions on a template: add text boxes, drag them where they go,
 * pinch or pull the corner handle to resize. On a GIF, a timeline sets when
 * each box's text shows. iOS: MemeEditorView.swift (still only there).
 */
@Composable
fun MemeEditorScreen(template: MemeTemplate, state: MemeEditorState, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val colors = LocalNostrVaultColors.current
    val painter = remember { MemeCaptionPainter.of(context) }
    val focus = LocalFocusManager.current
    val textFocus = remember { FocusRequester() }
    var attempt by remember { mutableIntStateOf(0) }
    var loadError by remember { mutableStateOf<String?>(null) }
    var selectedId by remember { mutableStateOf<String?>(null) }
    var timeMs by remember { mutableIntStateOf(0) }
    var playing by remember { mutableStateOf(false) }
    var focusOnSelect by remember { mutableStateOf(false) }

    LaunchedEffect(attempt) {
        if (state.picture != null) return@LaunchedEffect
        loadError = null
        try {
            val loaded = MemePicture.load(template)
            state.picture = loaded
            if (state.boxes.isEmpty()) {
                state.opened = MemeTextBox.starting(minOf(3, template.boxCount))
                state.boxes = state.opened
                selectedId = state.boxes.first().id
            }
            playing = loaded is MemePicture.Animated
        } catch (e: Exception) {
            loadError = e.message?.takeIf { it.isNotBlank() } ?: MemePicture.LOAD_FAILED
        }
    }

    val picture = state.picture
    val gif = (picture as? MemePicture.Animated)?.gif
    // Plays the GIF at its own frame timing.
    LaunchedEffect(playing, gif) {
        if (!playing || gif == null) return@LaunchedEffect
        while (true) {
            val i = gif.frameAt(timeMs)
            val end = gif.startOf(i) + gif.delaysMs[i]
            delay((end - timeMs).coerceAtLeast(10).toLong())
            timeMs = if (i == gif.frames.lastIndex) 0 else end
        }
    }

    fun update(box: MemeTextBox) {
        state.boxes = state.boxes.map { if (it.id == box.id) box else it }
    }

    val selected = state.boxes.firstOrNull { it.id == selectedId }
    LaunchedEffect(selectedId, focusOnSelect) {
        if (focusOnSelect && selectedId != null) {
            runCatching { textFocus.requestFocus() }
            focusOnSelect = false
        }
    }

    Column(modifier.fillMaxSize()) {
        when {
            picture != null -> {
                BoxWithConstraints(
                    Modifier.weight(1f).fillMaxWidth().padding(16.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    val density = LocalDensity.current
                    val spaceW = with(density) { maxWidth.toPx() }
                    val spaceH = with(density) { maxHeight.toPx() }
                    val ratio = picture.width.toFloat() / maxOf(1, picture.height)
                    val size = if (spaceW / spaceH > ratio) IntSize((spaceH * ratio).toInt(), spaceH.toInt())
                        else IntSize(spaceW.toInt(), (spaceW / ratio).toInt())
                    if (size.width > 0 && size.height > 0) {
                        val frame = gif?.frameAt(timeMs) ?: 0
                        MemeCanvas(
                            picture = picture,
                            frame = frame,
                            fraction = gif?.let { it.startOf(frame).toFloat() / it.durationMs.coerceAtLeast(1) } ?: 0f,
                            boxes = state.boxes,
                            selectedId = selectedId,
                            painter = painter,
                            sizePx = size,
                            accent = colors.primary,
                            onSelect = { id ->
                                if (selectedId != id) { selectedId = id; focusOnSelect = true }
                            },
                            onDeselect = { selectedId = null; focus.clearFocus() },
                            onChange = ::update,
                            contentDescription = template.name,
                        )
                    }
                }
                Controls(
                    state = state,
                    selected = selected,
                    accent = colors.primary,
                    textFocus = textFocus,
                    onText = { text -> selected?.let { update(it.copy(text = text)) } },
                    onDelete = {
                        state.boxes = state.boxes.filter { it.id != selectedId }
                        selectedId = null
                        focus.clearFocus()
                    },
                    onAdd = {
                        val box = MemeTextBox.added(state.boxes.lastOrNull())
                        state.boxes = state.boxes + box
                        selectedId = box.id
                        focusOnSelect = true
                    },
                    timeline = gif?.let {
                        {
                            MemeTimeline(
                                gif = it,
                                timeMs = timeMs,
                                playing = playing,
                                accent = colors.primary,
                                onPlayToggle = { playing = !playing },
                                onSeek = { ms -> playing = false; timeMs = ms },
                                selected = selected,
                                onRange = { a, b -> selected?.let { s -> update(s.withRange(a, b)) } },
                            )
                        }
                    },
                )
            }
            loadError != null -> MemeMessage(loadError!!) {
                Button(onClick = { attempt++ }) { Text("Try Again") }
            }
            else -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                CircularProgressIndicator(color = colors.primary)
            }
        }
    }
}

@Composable
private fun Controls(
    state: MemeEditorState,
    selected: MemeTextBox?,
    accent: androidx.compose.ui.graphics.Color,
    textFocus: FocusRequester,
    onText: (String) -> Unit,
    onDelete: () -> Unit,
    onAdd: () -> Unit,
    timeline: (@Composable () -> Unit)?,
) {
    Column(
        Modifier.fillMaxWidth().padding(horizontal = 16.dp).padding(bottom = 12.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        timeline?.invoke()
        if (selected != null) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                OutlinedTextField(
                    value = selected.text,
                    onValueChange = onText,
                    placeholder = { Text("Type your caption") },
                    maxLines = 3,
                    shape = RoundedCornerShape(10.dp),
                    modifier = Modifier.weight(1f).focusRequester(textFocus),
                )
                IconButton(onClick = onDelete, modifier = Modifier.size(48.dp)) {
                    Icon(Icons.Filled.Delete, "Delete this text box", tint = ErrorRed)
                }
            }
        }
        state.error?.let { Text(it, color = ErrorRed, fontSize = 13.sp) }
        Row(verticalAlignment = Alignment.CenterVertically) {
            TextButton(
                onClick = onAdd,
                modifier = Modifier.background(accent.copy(alpha = 0.12f), CircleShape),
            ) {
                Icon(Icons.Filled.Add, null, tint = accent, modifier = Modifier.size(18.dp))
                Spacer(Modifier.width(6.dp))
                Text("Add Text", color = accent, fontWeight = FontWeight.SemiBold)
            }
            Spacer(Modifier.weight(1f))
            if (state.exporting) {
                CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp, color = accent)
            } else {
                Text(
                    if (selected == null) "Tap a box to type" else "Drag to move · pinch or pull the corner to resize",
                    color = SecondaryText, fontSize = 12.sp, maxLines = 1,
                )
            }
        }
        Spacer(Modifier.height(0.dp))
    }
}
