package com.nostrvault.ui.screens.groups

import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.text.style.TextOverflow
import com.nostrvault.ui.theme.ErrorRed

/**
 * The confirms behind a group admin's destructive tools (GroupAdmin): delete a
 * message, remove someone, delete the group. Apple twin: GroupAdminDialogs.swift.
 */

/** The long-press row on a message, for admins. */
@Composable
internal fun GroupDeleteMenuItem(onClick: () -> Unit) {
    DropdownMenuItem(text = { Text("Delete for everyone", color = ErrorRed) }, onClick = onClick)
}

@Composable
internal fun GroupDeleteMessageDialog(preview: String, onConfirm: () -> Unit, onDismiss: () -> Unit) {
    GroupConfirmDialog(
        title = "Delete this message?",
        text = "“${com.nostrvault.data.model.MessageLine.of(preview).take(140)}”\n\nThe group's relay deletes it for everyone.",
        action = "Delete",
        onConfirm = onConfirm,
        onDismiss = onDismiss,
    )
}

@Composable
internal fun GroupRemoveMemberDialog(name: String, onConfirm: () -> Unit, onDismiss: () -> Unit) {
    GroupConfirmDialog(
        title = "Remove $name?",
        text = "They leave the group and can't read or post in it. On most relays they can't join again by themselves.",
        action = "Remove",
        onConfirm = onConfirm,
        onDismiss = onDismiss,
    )
}

@Composable
internal fun GroupDeleteGroupDialog(name: String, onConfirm: () -> Unit, onDismiss: () -> Unit) {
    GroupConfirmDialog(
        title = "Delete $name?",
        text = "The relay removes everyone and the group's details, for good. This can't be undone.",
        action = "Delete group",
        onConfirm = onConfirm,
        onDismiss = onDismiss,
    )
}

@Composable
private fun GroupConfirmDialog(title: String, text: String, action: String, onConfirm: () -> Unit, onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title, maxLines = 2, overflow = TextOverflow.Ellipsis) },
        text = { Text(text) },
        confirmButton = { TextButton(onClick = onConfirm) { Text(action, color = ErrorRed) } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}
