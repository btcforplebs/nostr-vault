package com.nostrvault.ui.screens

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.service.NIP46SignRetries
import com.nostrvault.service.SignerPostFailure
import com.nostrvault.ui.notification.STILL_TRYING
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.SecondaryText

/** Whether the composer's error is a post the remote signer didn't sign (it then offers Try Again). */
internal fun isSignerPostFailure(message: String?): Boolean =
    message?.startsWith(SignerPostFailure.TITLE + ":") == true

/**
 * "Not Posted: <why>. Your note is still here and saved as a draft." with
 * Try Again and Keep Editing (meshign#33). iOS ComposeView's "Not Posted" alert.
 */
@Composable
internal fun ComposeSignerFailure(message: String, onTryAgain: () -> Unit, onKeepEditing: () -> Unit) {
    Surface(
        color = ErrorRed.copy(alpha = 0.1f),
        shape = RoundedCornerShape(8.dp),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(Modifier.padding(start = 12.dp, end = 4.dp, top = 12.dp)) {
            Text(text = message, color = ErrorRed, fontSize = 14.sp)
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                TextButton(onClick = onKeepEditing) { Text("Keep Editing") }
                TextButton(onClick = onTryAgain) { Text("Try Again", fontWeight = FontWeight.SemiBold) }
            }
        }
    }
    Spacer(Modifier.height(8.dp))
}

/** While a post's sign is being asked again: "Still trying your signer…" with Cancel (Meshign e5c1199a step 3). */
@Composable
internal fun ComposeSignerRetryLine(isPublishing: Boolean) {
    val retrying by NIP46SignRetries.retrying.collectAsState()
    if (!isPublishing || !retrying) return
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        modifier = Modifier.fillMaxWidth(),
    ) {
        CircularProgressIndicator(Modifier.size(14.dp), color = SecondaryText, strokeWidth = 1.5.dp)
        Text(STILL_TRYING, color = SecondaryText, fontSize = 13.sp, fontWeight = FontWeight.Medium, modifier = Modifier.weight(1f))
        TextButton(onClick = NIP46SignRetries::cancelAll) { Text("Cancel") }
    }
    Spacer(Modifier.height(8.dp))
}
