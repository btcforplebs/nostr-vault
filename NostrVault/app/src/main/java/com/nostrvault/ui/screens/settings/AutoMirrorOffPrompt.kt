package com.nostrvault.ui.screens.settings

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.nostrvault.service.MirroredMediaRemover
import com.nostrvault.service.mirrorFreeQuestion
import com.nostrvault.service.mirrorFreeResult
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.LocalNostrVaultColors

/**
 * After Auto-Mirror is switched off: offers to remove what it saved on this
 * phone ([MirroredMediaRemover]), then shows the removal and its result. The
 * switch is already off; Keep deletes nothing. iOS twin: Tidy's, same words.
 */
@Composable
internal fun AutoMirrorOffPrompt(
    offer: MirroredMediaRemover.OnPhone?,
    run: MirroredMediaRemover.Run,
    onKeep: () -> Unit,
    onRemove: () -> Unit,
    onDone: () -> Unit,
) {
    val colors = LocalNostrVaultColors.current
    when {
        run.running -> AlertDialog(
            onDismissRequest = {},
            title = { Text("Removing mirrored media") },
            text = {
                Column {
                    Text("${run.done} of ${run.total}")
                    Spacer(Modifier.height(12.dp))
                    LinearProgressIndicator(
                        progress = { if (run.total > 0) run.done.toFloat() / run.total else 0f },
                        modifier = Modifier.fillMaxWidth(),
                        color = colors.primary,
                    )
                    Spacer(Modifier.height(12.dp))
                    Text(AUTO_MIRROR_OFF_SAFETY)
                }
            },
            confirmButton = {},
        )
        run.finished -> AlertDialog(
            onDismissRequest = onDone,
            title = { Text("Mirrored media removed") },
            text = { Text(mirrorFreeResult(run)) },
            confirmButton = { TextButton(onClick = onDone) { Text("OK", color = colors.primaryText) } },
        )
        offer != null && offer.files > 0 -> AlertDialog(
            onDismissRequest = onKeep,
            title = { Text(mirrorFreeQuestion(offer.bytes)) },
            text = { Text(AUTO_MIRROR_OFF_SAFETY) },
            confirmButton = { TextButton(onClick = onRemove) { Text("Remove", color = ErrorRed) } },
            dismissButton = { TextButton(onClick = onKeep) { Text("Keep", color = colors.primaryText) } },
        )
    }
}

/** Same words as iOS (AutoMirrorFreeUp). */
internal const val AUTO_MIRROR_OFF_SAFETY = "Only files Auto-Mirror saved. Each one is removed only if your media servers " +
    "or another device has it right now; the rest stay. Nothing is deleted anywhere else."
