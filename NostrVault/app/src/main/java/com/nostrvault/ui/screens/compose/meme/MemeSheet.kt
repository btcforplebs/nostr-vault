package com.nostrvault.ui.screens.compose.meme

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.systemBarsPadding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.nostrvault.ui.components.DiscardPrompt
import com.nostrvault.ui.components.rememberDiscardGuard
import com.nostrvault.ui.theme.LocalNostrVaultColors
import kotlinx.coroutines.launch
import java.io.File

/**
 * The Meme button's full-screen sheet: pick a picture, write on it, Attach.
 * Hands back the finished file (PNG, or GIF for a GIF meme) for the composer
 * to attach and upload. iOS: MemePickerSheet + MemeEditorView.
 */
@Composable
fun MemeSheet(onDismiss: () -> Unit, onAttach: (File, String) -> Unit) {
    val context = LocalContext.current
    val colors = LocalNostrVaultColors.current
    val scope = rememberCoroutineScope()
    var template by remember { mutableStateOf<MemeTemplate?>(null) }
    var editor by remember { mutableStateOf(MemeEditorState()) }
    val painter = remember { MemeCaptionPainter.of(context) }
    val guard = rememberDiscardGuard()

    fun back() {
        if (editor.exporting) return
        guard.changed = template != null && editor.changed
        guard.leave { if (template != null) { template = null; editor = MemeEditorState() } else onDismiss() }
    }

    fun attach() {
        val picture = editor.picture ?: return
        if (!editor.canAttach) return
        val state = editor
        state.exporting = true
        state.error = null
        scope.launch {
            try {
                val result = MemeExporter.export(painter, picture, state.boxes, context.cacheDir)
                onAttach(result.file, result.mimeType)
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Throwable) {
                // OutOfMemoryError included: a failed export must not take the app down.
                state.error = MemeExporter.FAILED
            } finally {
                state.exporting = false
            }
        }
    }

    Dialog(
        onDismissRequest = ::back,
        properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false),
    ) {
        BackHandler(onBack = ::back)
        DiscardPrompt(guard, "meme")
        Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
            Column(Modifier.fillMaxSize().systemBarsPadding().imePadding()) {
                Row(
                    Modifier.fillMaxWidth().height(52.dp).padding(horizontal = 4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    val current = template
                    if (current == null) {
                        TextButton(onClick = onDismiss) { Text("Cancel", color = colors.primary) }
                    } else {
                        IconButton(onClick = ::back) {
                            Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back to templates", tint = colors.primary)
                        }
                    }
                    Text(
                        current?.name ?: "Make a Meme",
                        fontSize = 17.sp, fontWeight = FontWeight.Bold, maxLines = 1,
                        overflow = TextOverflow.Ellipsis, textAlign = TextAlign.Center,
                        modifier = Modifier.weight(1f),
                    )
                    if (current == null) {
                        // Balances Cancel so the title stays centred.
                        TextButton(onClick = {}, enabled = false) { Text("Cancel", color = androidx.compose.ui.graphics.Color.Transparent) }
                    } else {
                        TextButton(onClick = ::attach, enabled = editor.canAttach) {
                            Text("Attach", fontWeight = FontWeight.Bold, color = if (editor.canAttach) colors.primary else colors.primary.copy(alpha = 0.35f))
                        }
                    }
                }
                val current = template
                if (current == null) {
                    MemePickerScreen(onPick = { template = it; editor = MemeEditorState() })
                } else {
                    MemeEditorScreen(current, editor)
                }
            }
        }
    }
}
