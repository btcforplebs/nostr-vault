package com.nostrvault.ui.screens.settings

import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.ui.theme.*

/** Offers the old backup kept from an export that broke off ([HeldBackups]). */
@Composable
internal fun HeldBackupCard(onSave: () -> Unit, onDelete: () -> Unit) {
    var confirming by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxWidth().padding(bottom = 20.dp)) {
        Text("An export didn't finish", color = PrimaryText, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
        Text(
            "The backup file it was replacing may be damaged. Nostr Vault kept a copy of the old backup.",
            color = SecondaryText, fontSize = 13.sp,
        )
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.padding(top = 8.dp)) {
            Button(
                onClick = onSave,
                colors = ButtonDefaults.buttonColors(containerColor = LocalNostrVaultColors.current.primary),
            ) { Text("Save the old backup") }
            TextButton(onClick = { confirming = true }) { Text("Delete copy", color = ErrorRed) }
        }
    }
    if (confirming) AlertDialog(
        onDismissRequest = { confirming = false },
        title = { Text("Delete the old backup?") },
        text = { Text("If its file was damaged, this copy is the only one left.") },
        confirmButton = { TextButton(onClick = { confirming = false; onDelete() }) { Text("Delete", color = ErrorRed) } },
        dismissButton = { TextButton(onClick = { confirming = false }) { Text("Cancel") } },
    )
}
