package com.nostrvault.ui.screens.podcasts.publish

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.podcast.ShowKeyExport
import com.nostrvault.data.podcast.ShowKeyRules
import com.nostrvault.ui.screens.settings.copySecretKey
import com.nostrvault.ui.theme.Ink
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import kotlinx.coroutines.launch

/**
 * "Keep a copy of this show's key" (Tron M2). A show key can't be rebuilt from your account, so before the show goes
 * out it must exist somewhere besides this phone: read back from a Desktop Vault, or exported as a password-locked
 * ncryptsec. [onSafe] runs once either is done. Without an HTTPS Desktop Vault only export is offered.
 * Apple twin `ShowKeyCopyStep.swift`.
 */
@Composable
fun ShowKeyCopyStep(show: String, title: String, model: PodcastPublishViewModel, onSafe: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val owner = model.owner
    val state = model.signer.state
    var safety by remember { mutableStateOf(ShowKeyRules.Safety(exported = state.exported(show, owner), canReadBack = model.backup.canReadBack)) }
    var saving by remember { mutableStateOf(false) }
    var saveError by remember { mutableStateOf<String?>(null) }
    var password by remember { mutableStateOf("") }
    var confirm by remember { mutableStateOf("") }
    var exportError by remember { mutableStateOf<String?>(null) }
    var locked by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(show) { if (state.isSafe(show, owner)) onSafe() }

    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text("Keep a copy of this show's key", color = PrimaryText, fontSize = 18.sp, fontWeight = FontWeight.Bold)
        Text(
            "Your show has its own key. It can't be rebuilt from your account, so if this phone is lost without a copy, the show is gone for good.",
            color = SecondaryText, fontSize = 13.sp,
        )
        Text((if (safety.canPublish) "✓ " else "⚠ ") + safety.line, color = PrimaryText, fontSize = 13.sp)
        if (safety.canReadBack) {
            Button(enabled = !saving, onClick = {
                saving = true
                saveError = null
                scope.launch {
                    val result = runCatching { model.backup.backup(show, title, owner) }
                    saving = false
                    result.onSuccess { safety = it; if (state.isSafe(show, owner)) onSafe() }
                        .onFailure { saveError = "Couldn't save it to a Desktop Vault: ${it.message ?: "try again"}." }
                }
            }) {
                if (saving) CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
                Text(if (saving) " Saving…" else "Save to my Desktop Vault")
            }
            saveError?.let { Text(it, color = SecondaryText, fontSize = 12.sp) }
        }
        Column(
            Modifier.fillMaxWidth().background(Ink.copy(alpha = 0.06f), RoundedCornerShape(12.dp)).padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text("Export the key", color = PrimaryText, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
            Text(ShowKeyRules.EXPORT_CAPTION, color = SecondaryText, fontSize = 12.sp)
            val ready = locked
            if (ready != null) {
                Text(ready, color = PrimaryText, fontSize = 11.sp, fontFamily = FontFamily.Monospace, maxLines = 3)
                Button(onClick = {
                    copySecretKey(context, ready)
                    ShowKeyExport.markExported(model.signer, show, owner)
                    safety = safety.copy(exported = true)
                    onSafe()
                }) { Text("Copy, I'll keep it safe") }
            } else {
                PasswordField(password, "Password (8 or more characters)") { password = it }
                PasswordField(confirm, "Same password again") { confirm = it }
                exportError?.let { Text(it, color = SecondaryText, fontSize = 12.sp) }
                Row(verticalAlignment = Alignment.CenterVertically) {
                    TextButton(enabled = password.isNotEmpty(), onClick = {
                        when (val r = ShowKeyExport.export(model.signer, show, owner, password, confirm)) {
                            is ShowKeyExport.Result.Locked -> { locked = r.ncryptsec; password = ""; confirm = ""; exportError = null }
                            is ShowKeyExport.Result.Password -> exportError = r.problem
                            ShowKeyExport.Result.NoKey -> exportError = "This show's key isn't on this phone for this account."
                            ShowKeyExport.Result.Failed -> exportError = "Couldn't lock the key. Nothing was made."
                        }
                    }) { Text("Lock the key") }
                }
            }
        }
    }
}

@Composable
private fun PasswordField(value: String, label: String, onChange: (String) -> Unit) {
    OutlinedTextField(
        value = value, onValueChange = onChange, singleLine = true, modifier = Modifier.fillMaxWidth(),
        label = { Text(label) }, visualTransformation = PasswordVisualTransformation(),
        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password, autoCorrectEnabled = false),
    )
}
