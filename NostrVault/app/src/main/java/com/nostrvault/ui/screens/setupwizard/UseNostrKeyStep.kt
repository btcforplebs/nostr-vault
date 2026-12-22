package com.nostrvault.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Key
import androidx.compose.material.icons.filled.Visibility
import androidx.compose.material.icons.filled.VisibilityOff
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.setup.IdentityInput
import com.nostrvault.setup.identityChecksumOK
import com.nostrvault.ui.components.IdentityInputField
import com.nostrvault.ui.components.ModeCard
import com.nostrvault.ui.components.ModeTone
import com.nostrvault.ui.components.NostrConnectPairing
import com.nostrvault.ui.components.SignerWakingNote
import com.nostrvault.ui.components.identityFieldShowsSecret
import com.nostrvault.ui.components.modeLine
import com.nostrvault.ui.components.modeLine
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText

// The "I already use Nostr" path: one key field, a relay check, then the
// import tour. Same as iOS UseNostrSteps.swift (design: Tory's mockup,
// ~/.buzz/OUTBOX/i-use-nostr-mockup.html).

internal val Muted = SecondaryText.copy(alpha = 0.6f)

// ══════════════════════════════════════════════════════════════════
// Your key
// ══════════════════════════════════════════════════════════════════

/**
 * One field for whatever the person already has. What they paste decides the
 * mode ([IdentityInput]): an npub or name@domain is read-only, a private key
 * or a signer app can post. Replaces the Full Setup / Browse choice.
 */
@Composable
internal fun UseNostrKeyStep(viewModel: SetupWizardViewModel) {
    val raw by viewModel.useNostrInput.collectAsState()
    // A pasted nsec shows in full in the field.
    com.nostrvault.ui.components.SecureWindowEffect(identityFieldShowsSecret(raw))
    val password by viewModel.useNostrPassword.collectAsState()
    val confirm by viewModel.useNostrConfirm.collectAsState()
    val error by viewModel.error.collectAsState()
    val isWorking by viewModel.isLoading.collectAsState()
    val isAmberAvailable by viewModel.isAmberAvailable.collectAsState()
    val focusManager = LocalFocusManager.current
    var showingSigner by rememberSaveable { mutableStateOf(false) }
    var showPassword by remember { mutableStateOf(false) }

    val kind = remember(raw) { IdentityInput.parse(raw) }
    val checksumOK = remember(kind) { identityChecksumOK(kind) }
    val line = modeLine(kind, checksumOK)
    val isUsable = line != null && line.tone != ModeTone.ERROR
    val needsPassword = (kind is IdentityInput.SecretKey && checksumOK) || kind is IdentityInput.EncryptedSecretKey
    val isNewPassword = kind is IdentityInput.SecretKey
    val passwordProblem = if (needsPassword) viewModel.useNostrPasswordProblem(kind) else null
    val canContinue = isUsable && passwordProblem == null
    val submit = { if (canContinue && !isWorking) { focusManager.clearFocus(); viewModel.continueUseNostr() } }

    Column(horizontalAlignment = Alignment.CenterHorizontally) {
        Text(
            "Who are you on Nostr?",
            color = PrimaryText,
            fontSize = 24.sp,
            fontWeight = FontWeight.SemiBold,
            textAlign = TextAlign.Center,
        )
        Spacer(Modifier.height(8.dp))
        Text(
            "Paste your public key or name@domain to read. Add your private key to post too.",
            color = SecondaryText,
            fontSize = 15.sp,
            lineHeight = 21.sp,
            textAlign = TextAlign.Center,
        )
        Spacer(Modifier.height(20.dp))

        IdentityInputField(
            value = raw,
            onValueChange = viewModel::setUseNostrInput,
            accent = WizardAccent,
            colors = wizardTextFieldColors(),
            imeAction = if (needsPassword) ImeAction.Next else ImeAction.Go,
            onGo = submit,
        )

        line?.let {
            Spacer(Modifier.height(16.dp))
            ModeCard(it, background = WizardBgCard)
        }

        if (needsPassword) {
            Spacer(Modifier.height(16.dp))
            OutlinedTextField(
                value = password,
                onValueChange = viewModel::setUseNostrPassword,
                label = {
                    Text(
                        if (kind is IdentityInput.EncryptedSecretKey) "Password for this key"
                        else "Choose a password to lock your key on this device",
                    )
                },
                singleLine = true,
                visualTransformation = if (showPassword) VisualTransformation.None else PasswordVisualTransformation(),
                trailingIcon = {
                    IconButton(onClick = { showPassword = !showPassword }) {
                        Icon(
                            if (showPassword) Icons.Default.VisibilityOff else Icons.Default.Visibility,
                            contentDescription = if (showPassword) "Hide password" else "Show password",
                            tint = WizardAccent,
                        )
                    }
                },
                isError = isNewPassword && password.isNotEmpty() && password.length < 8,
                supportingText = if (isNewPassword && password.isNotEmpty() && password.length < 8) {
                    { Text("Password must be at least 8 characters", color = ErrorRed) }
                } else null,
                keyboardOptions = KeyboardOptions(
                    keyboardType = KeyboardType.Password,
                    imeAction = if (isNewPassword) ImeAction.Next else ImeAction.Go,
                ),
                keyboardActions = KeyboardActions(onGo = { submit() }),
                colors = wizardTextFieldColors(),
                modifier = Modifier.fillMaxWidth(),
            )
            // A new password for a pasted nsec: typed twice, as on New to
            // Nostr, because a typo here means the key can't be unlocked.
            if (isNewPassword) {
                Spacer(Modifier.height(8.dp))
                OutlinedTextField(
                    value = confirm,
                    onValueChange = viewModel::setUseNostrConfirm,
                    label = { Text("Confirm password") },
                    singleLine = true,
                    visualTransformation = if (showPassword) VisualTransformation.None else PasswordVisualTransformation(),
                    isError = confirm.isNotEmpty() && confirm != password,
                    supportingText = if (confirm.isNotEmpty() && confirm != password) {
                        { Text("Passwords do not match", color = ErrorRed) }
                    } else null,
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password, imeAction = ImeAction.Go),
                    keyboardActions = KeyboardActions(onGo = { submit() }),
                    colors = wizardTextFieldColors(),
                    modifier = Modifier.fillMaxWidth(),
                )
                Spacer(Modifier.height(8.dp))
                Text(
                    "This password locks the secret key you just saved. It stays on this device only and is never sent to us or any server. We cannot recover or reset it. If you forget it, the secret key you saved is your only way back in.",
                    color = SecondaryText,
                    fontSize = 12.sp,
                    lineHeight = 16.sp,
                )
            }
        }

        if (!kind.canPost) {
            Spacer(Modifier.height(16.dp))
            SignerSection(
                isAmberAvailable = isAmberAvailable,
                showingSigner = showingSigner,
                onShowSigner = { showingSigner = true },
                onAmber = viewModel::useAmberForUseNostr,
                pairing = {
                    NostrConnectPairing(
                        accent = WizardAccent,
                        onPaired = { request, signerPubkey -> viewModel.pairNostrConnect(request, signerPubkey) },
                    )
                },
            )
        }

        error?.let {
            Spacer(Modifier.height(12.dp))
            Text(it, color = ErrorRed, fontSize = 13.sp, textAlign = TextAlign.Center)
        }

        Spacer(Modifier.height(20.dp))
        WizardPrimaryButton(
            text = if (isWorking) "Checking…" else "Continue",
            enabled = canContinue,
            isLoading = isWorking,
            onClick = submit,
        )
        if (isWorking) SignerWakingNote(color = Muted)
        Spacer(Modifier.height(12.dp))
        Text(
            "Your private key stays on this device. It's never sent anywhere.",
            color = Muted,
            fontSize = 12.sp,
            textAlign = TextAlign.Center,
        )
    }
}

/** "or", then the signer apps: Amber when it's installed (Android's usual
 *  signer), and a nostrconnect:// pairing for any other. */
@Composable
private fun SignerSection(
    isAmberAvailable: Boolean,
    showingSigner: Boolean,
    onShowSigner: () -> Unit,
    onAmber: () -> Unit,
    pairing: @Composable () -> Unit,
) {
    if (showingSigner) {
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            pairing()
            Spacer(Modifier.height(8.dp))
            Text("Or paste a bunker:// link from any signer app above.", color = Muted, fontSize = 12.sp)
        }
        return
    }
    Row(verticalAlignment = Alignment.CenterVertically) {
        HorizontalDivider(Modifier.weight(1f), color = WizardBorderSubtle)
        Text("or", color = Muted, fontSize = 12.sp, modifier = Modifier.padding(horizontal = 8.dp))
        HorizontalDivider(Modifier.weight(1f), color = WizardBorderSubtle)
    }
    Spacer(Modifier.height(12.dp))
    if (isAmberAvailable) {
        SignerButton("Use Amber", onAmber)
        Spacer(Modifier.height(8.dp))
    }
    SignerButton("Use a signer app", onShowSigner)
}

@Composable
private fun SignerButton(text: String, onClick: () -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.Center,
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 48.dp)
            .clip(RoundedCornerShape(12.dp))
            .background(WizardBgElevated)
            .clickable(onClick = onClick),
    ) {
        Icon(Icons.Default.Key, contentDescription = null, tint = PrimaryText, modifier = Modifier.size(18.dp))
        Spacer(Modifier.width(8.dp))
        Text(text, color = PrimaryText, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
    }
}
