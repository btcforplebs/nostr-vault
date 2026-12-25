package com.nostrvault.ui.screens

import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.ui.theme.*
import com.nostrvault.ui.components.ProseKeyboardOptions

/** Trim the tapped paragraph to the part worth keeping, optionally add a thought. */
@Composable
internal fun HighlightDialog(
    initialPassage: String,
    onDismiss: () -> Unit,
    /** The passage, the comment, and what to call with whether it was signed. */
    onPublish: (String, String, (Boolean) -> Unit) -> Unit,
) {
    val colors = LocalNostrVaultColors.current
    var passage by remember { mutableStateOf(initialPassage) }
    var comment by remember { mutableStateOf("") }
    var signing by remember { mutableStateOf(false) }
    var refused by remember { mutableStateOf(false) }
    val canPublish = passage.isNotBlank() && !signing
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Highlight") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                OutlinedTextField(
                    value = passage,
                    onValueChange = { passage = it },
                    label = { Text("Delete what you don't want to keep") },
                    minLines = 3,
                    maxLines = 8,
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = comment,
                    onValueChange = { comment = it },
                    label = { Text("Your thoughts (optional)") },
                    keyboardOptions = ProseKeyboardOptions,
                    maxLines = 4,
                    modifier = Modifier.fillMaxWidth(),
                )
                if (refused) Text("Not signed, so nothing was published. Your words are still here.", color = ErrorRed, fontSize = 13.sp)
            }
        },
        confirmButton = {
            TextButton(
                onClick = {
                    signing = true
                    refused = false
                    onPublish(passage, comment) { signed -> signing = false; refused = !signed }
                },
                enabled = canPublish,
            ) {
                Text(if (signing) "Signing…" else "Publish", color = if (canPublish) colors.primary else SecondaryText)
            }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}
