package com.nostrvault.ui.screens.settings

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.setup.IdentityInput
import com.nostrvault.setup.identityChecksumOK
import com.nostrvault.ui.components.IdentityInputField
import com.nostrvault.ui.components.ModeCard
import com.nostrvault.ui.components.ModeTone
import com.nostrvault.ui.components.NostrConnectPairing
import com.nostrvault.ui.components.SecureWindowEffect
import com.nostrvault.ui.components.SignerWakingNote
import com.nostrvault.ui.components.identityFieldShowsSecret
import com.nostrvault.ui.components.modeLine
import com.nostrvault.ui.theme.*
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

/**
 * Add Account: sign-in's one field ([IdentityInputField]) with its hints, and pairing with a signer app below it.
 * The add runs in this section's scope, so Cancel or leaving the screen stops it before anything is saved
 * ([AccountAdder]).
 */
@Composable
internal fun AddAccountSection(viewModel: AccountSettingsViewModel) {
    var expanded by remember { mutableStateOf(false) }
    if (expanded) {
        AddAccountForm(viewModel, onClose = { expanded = false })
    } else {
        OutlinedButton(onClick = { expanded = true }, modifier = Modifier.fillMaxWidth()) {
            Text("Add Account")
        }
    }
}

/** Gone from the screen, its text is gone too: a pasted key doesn't wait here for the next time. */
@Composable
private fun AddAccountForm(viewModel: AccountSettingsViewModel, onClose: () -> Unit) {
    val colors = LocalNostrVaultColors.current
    val focusManager = LocalFocusManager.current
    val scope = rememberCoroutineScope()
    // Not rememberSaveable: a key must not go into the saved screen state.
    var raw by remember { mutableStateOf("") }
    var password by remember { mutableStateOf("") }
    var error by remember { mutableStateOf<String?>(null) }
    var adding by remember { mutableStateOf<Job?>(null) }

    SecureWindowEffect(identityFieldShowsSecret(raw))
    val kind = remember(raw) { IdentityInput.parse(raw) }
    val line = remember(kind) { modeLine(kind, identityChecksumOK(kind)) }
    val needsPassword = kind is IdentityInput.EncryptedSecretKey
    val working = adding != null
    val canContinue = line != null && line.tone != ModeTone.ERROR && (!needsPassword || password.isNotEmpty())
    val fieldColors = OutlinedTextFieldDefaults.colors(
        focusedTextColor = PrimaryText, unfocusedTextColor = PrimaryText,
        cursorColor = colors.primary, focusedBorderColor = colors.primary,
    )
    val submit: () -> Unit = {
        if (canContinue && !working) {
            focusManager.clearFocus()
            error = null
            adding = scope.launch {
                val problem = viewModel.addAccount(kind, password)
                adding = null
                if (problem == null) onClose() else error = problem
            }
        }
    }

    Text("Add Account", color = SecondaryText, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
    Spacer(Modifier.height(8.dp))
    IdentityInputField(
        value = raw,
        onValueChange = { raw = it; password = ""; error = null },
        accent = colors.primary,
        colors = fieldColors,
        imeAction = if (needsPassword) ImeAction.Next else ImeAction.Go,
        onGo = submit,
        enabled = !working,
    )
    line?.let {
        Spacer(Modifier.height(12.dp))
        ModeCard(it, background = Surface2)
    }
    if (needsPassword) {
        // A NIP-49 key opens with the password it was made with.
        OutlinedTextField(
            value = password,
            onValueChange = { password = it; error = null },
            enabled = !working,
            label = { Text("Password for this key") },
            visualTransformation = PasswordVisualTransformation(),
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password, imeAction = ImeAction.Go),
            keyboardActions = KeyboardActions(onGo = { submit() }),
            singleLine = true,
            modifier = Modifier.fillMaxWidth().padding(top = 8.dp),
            colors = fieldColors,
        )
    }
    error?.let {
        Spacer(Modifier.height(8.dp))
        Text(it, color = ErrorRed, fontSize = 13.sp)
    }
    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(top = 8.dp)) {
        Button(
            onClick = submit,
            enabled = canContinue && !working,
            colors = ButtonDefaults.buttonColors(containerColor = colors.primary),
        ) { Text(if (working) "Checking…" else "Continue") }
        Spacer(Modifier.width(8.dp))
        // Leaving cancels the add with the scope.
        TextButton(onClick = onClose) { Text("Cancel") }
    }
    if (working && kind is IdentityInput.RemoteSigner) {
        Text("Approve the connection in your signer app", color = SecondaryText, fontSize = 12.sp)
        SignerWakingNote(color = SecondaryText)
    }

    if (!kind.canPost && !working) {
        Spacer(Modifier.height(12.dp))
        Text("Or connect a signer app", color = SecondaryText, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
        Spacer(Modifier.height(8.dp))
        // Amber comes in here too: its direct link (NIP-55) only ever signs for the Vault's own account
        // (AmberSignerService.signEvent), so an added account pairs with it as a remote signer.
        NostrConnectPairing(
            accent = colors.primary,
            onPaired = { request, signerPubkey ->
                val problem = viewModel.pairNostrConnect(request, signerPubkey)
                if (problem == null) onClose()
                problem
            },
        )
    }
}
