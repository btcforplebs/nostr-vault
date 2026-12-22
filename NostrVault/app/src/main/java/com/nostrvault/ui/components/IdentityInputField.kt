package com.nostrvault.ui.components

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.ErrorOutline
import androidx.compose.material.icons.filled.QrCodeScanner
import androidx.compose.material.icons.filled.Visibility
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextFieldColors
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.journeyapps.barcodescanner.ScanContract
import com.journeyapps.barcodescanner.ScanOptions
import com.nostrvault.setup.IdentityInput
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.SuccessGreen

/**
 * The one field for whatever a person already has: an npub, name@domain, a private key, an encrypted key or a
 * bunker:// link, typed, pasted or scanned. Sign-in and Settings › Add Account share it; [modeLine] says what
 * the text means.
 */
@Composable
internal fun IdentityInputField(
    value: String,
    onValueChange: (String) -> Unit,
    accent: Color,
    colors: TextFieldColors,
    imeAction: ImeAction,
    onGo: () -> Unit,
    enabled: Boolean = true,
) {
    val scanner = rememberLauncherForActivityResult(ScanContract()) { result ->
        result.contents?.trim()?.let(onValueChange)
    }
    OutlinedTextField(
        value = value,
        onValueChange = onValueChange,
        enabled = enabled,
        placeholder = { Text("npub, name@domain, nsec or bunker://", fontFamily = FontFamily.Monospace, fontSize = 14.sp) },
        textStyle = androidx.compose.ui.text.TextStyle(fontFamily = FontFamily.Monospace, fontSize = 15.sp),
        singleLine = true,
        trailingIcon = {
            IconButton(enabled = enabled, onClick = {
                scanner.launch(
                    ScanOptions().apply {
                        setDesiredBarcodeFormats(ScanOptions.QR_CODE)
                        setPrompt("Scan your key or signer link")
                        setBeepEnabled(false)
                        setOrientationLocked(true)
                    },
                )
            }) {
                Icon(Icons.Default.QrCodeScanner, contentDescription = "Scan a QR code", tint = accent)
            }
        },
        // The keyboard covers the button on a phone; its action does the same.
        keyboardOptions = KeyboardOptions(
            autoCorrectEnabled = false,
            keyboardType = KeyboardType.Ascii,
            imeAction = imeAction,
        ),
        keyboardActions = KeyboardActions(onGo = { onGo() }),
        colors = colors,
        modifier = Modifier
            .fillMaxWidth()
            .semantics { contentDescription = "Your key or name" },
    )
}

/**
 * Whether [IdentityInputField] shows a secret key: an nsec anywhere in it, with a nostr: prefix or other text
 * around it. The screen holding the field is protected while this is true (SecureWindowEffect).
 */
internal fun identityFieldShowsSecret(text: String): Boolean = text.contains("nsec1", ignoreCase = true)

internal enum class ModeTone { READ, POST, ERROR }
internal data class ModeLine(val tone: ModeTone, val title: String, val detail: String)

/** What the pasted thing means, in one line. Shape first, then the checksum,
 *  so a cut-off key says so before Continue. */
internal fun modeLine(kind: IdentityInput, checksumOK: Boolean): ModeLine? {
    if ((kind is IdentityInput.PublicKey || kind is IdentityInput.SecretKey) && !checksumOK) {
        return ModeLine(
            ModeTone.ERROR, "That doesn't look complete",
            "Check that you copied the whole key. npub and nsec keys are 63 characters.",
        )
    }
    return when (kind) {
        IdentityInput.Empty -> null
        is IdentityInput.PublicKey -> ModeLine(
            ModeTone.READ, "Read-only",
            "You can see your feed, notes and follows. Add your private key later in Settings to post.",
        )
        is IdentityInput.Nip05 -> ModeLine(
            ModeTone.READ, "${kind.name} · read-only",
            "We'll look this up when you continue. Add your private key later in Settings to post.",
        )
        is IdentityInput.SecretKey -> ModeLine(
            ModeTone.POST, "You can post",
            "Post, reply, DM and zap. Your key is saved encrypted on this device.",
        )
        is IdentityInput.EncryptedSecretKey -> ModeLine(
            ModeTone.POST, "Encrypted key · you can post", "Enter the password you locked it with.",
        )
        is IdentityInput.RemoteSigner -> ModeLine(
            ModeTone.POST, "Signer link · you can post", "Continue connects to your signer app. It approves each post.",
        )
        IdentityInput.HexKey, IdentityInput.Unrecognised -> ModeLine(ModeTone.ERROR, "That doesn't look right", kind.hint.orEmpty())
    }
}

@Composable
internal fun ModeCard(line: ModeLine, background: Color) {
    val color = when (line.tone) {
        ModeTone.READ -> SecondaryText
        ModeTone.POST -> SuccessGreen
        ModeTone.ERROR -> ErrorRed
    }
    val icon = when (line.tone) {
        ModeTone.READ -> Icons.Default.Visibility
        ModeTone.POST -> Icons.Default.CheckCircle
        ModeTone.ERROR -> Icons.Default.ErrorOutline
    }
    Row(
        verticalAlignment = Alignment.Top,
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(12.dp))
            .background(background)
            .border(1.dp, color.copy(alpha = 0.5f), RoundedCornerShape(12.dp))
            .padding(12.dp)
            .semantics(mergeDescendants = true) {},
    ) {
        Icon(icon, contentDescription = null, tint = color, modifier = Modifier.size(20.dp))
        Spacer(Modifier.width(10.dp))
        Column {
            Text(line.title, color = PrimaryText, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
            Spacer(Modifier.height(3.dp))
            Text(line.detail, color = SecondaryText, fontSize = 13.sp, lineHeight = 18.sp)
        }
    }
}
