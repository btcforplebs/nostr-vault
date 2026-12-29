package com.nostrvault.ui.components

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.platform.LocalContext

/** Something Android has to allow, and what it is for. After two refusals Android stops asking, so the tap says why. */
enum class RefusedPermission(val title: String, val text: String) {
    CAMERA("The camera is off for Nostr Vault", "To record a video, allow Camera in Android's settings for Nostr Vault."),
    MICROPHONE("The microphone is off for Nostr Vault", "To talk in a voice room, allow Microphone in Android's settings for Nostr Vault."),
}

@Composable
fun PermissionRefusedDialog(what: RefusedPermission, onDismiss: () -> Unit) {
    val context = LocalContext.current
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(what.title) },
        text = { Text(what.text) },
        confirmButton = {
            TextButton(onClick = { onDismiss(); openAppSettings(context) }) { Text("Open Settings") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Not now") } },
    )
}

/** Android's own page for this app, where a refused permission can be allowed. */
fun openAppSettings(context: Context) {
    val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.packageName, null))
    runCatching { context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
}
