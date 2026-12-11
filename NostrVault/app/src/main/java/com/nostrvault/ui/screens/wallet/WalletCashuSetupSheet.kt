package com.nostrvault.ui.screens.wallet

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.service.cashu.MintChoice
import com.nostrvault.ui.screens.WalletSectionLabel
import com.nostrvault.ui.screens.settings.SettingsHelp
import com.nostrvault.ui.screens.walletFieldColors
import com.nostrvault.ui.theme.*

/**
 * Pick the built-in wallet's mints (D3, Option B of
 * RESEARCH/NV_WALLET_MINT_ONBOARDING_2026_12_11.md): every mint with how many
 * people you follow recommend it, a Suggested badge on the vetted few, a
 * "Paste a mint URL" row, and Create wallet, which stays off until at least
 * one mint is ticked. Nothing starts ticked. Apple twin: `WalletCashuSetup.swift`.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun WalletCashuSetupSheet(
    onDismiss: () -> Unit,
    onCreated: (note: String?) -> Unit,
    vm: WalletCashuSetupViewModel = hiltViewModel(),
) {
    val choices by vm.choices.collectAsState()
    val loading by vm.loading.collectAsState()
    val selected by vm.selected.collectAsState()
    val creating by vm.creating.collectAsState()
    val error by vm.error.collectAsState()
    val colors = LocalNostrVaultColors.current

    LaunchedEffect(Unit) { vm.load() }

    ModalBottomSheet(
        onDismissRequest = { if (!creating) onDismiss() },
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = WindowBackground,
    ) {
        Column(
            Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 16.dp).padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Text("Set up your built-in wallet", color = PrimaryText, fontSize = 20.sp, fontWeight = FontWeight.SemiBold)
            Text(
                "A mint holds your sats. Pick one or two you trust. You can add or move mints later.",
                color = SecondaryText,
                fontSize = 14.sp,
            )
            WalletCard {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.weight(1f)) { WalletSectionLabel("Mints", SettingsHelp.WALLET_MINTS) }
                    if (loading) CircularProgressIndicator(Modifier.size(14.dp), strokeWidth = 2.dp)
                }
                choices.forEachIndexed { i, mint ->
                    if (i > 0) HorizontalDivider(color = SecondaryText.copy(alpha = 0.15f))
                    MintRow(mint, mint.url in selected, enabled = !creating) { vm.toggle(mint.url) }
                }
            }
            PasteMintRow(vm, enabled = !creating)
            error?.let { Text(it, color = MaterialTheme.colorScheme.error, fontSize = 13.sp) }
            Button(
                onClick = { vm.create(onCreated) },
                enabled = selected.isNotEmpty() && !creating,
                colors = ButtonDefaults.buttonColors(containerColor = colors.primary, contentColor = OnAccent),
                modifier = Modifier.fillMaxWidth(),
            ) { Text(if (creating) "Creating…" else "Create wallet") }
        }
    }
}

@Composable
private fun MintRow(mint: MintChoice, checked: Boolean, enabled: Boolean, onToggle: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().clickable(enabled = enabled, onClick = onToggle).padding(vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Checkbox(checked = checked, onCheckedChange = { onToggle() }, enabled = enabled)
        Column(Modifier.weight(1f)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(mint.name, color = PrimaryText, fontSize = 15.sp, fontWeight = FontWeight.Medium)
                if (mint.suggested) {
                    Spacer(Modifier.width(8.dp))
                    SuggestedBadge()
                }
            }
            Text(mint.url.removePrefix("https://"), color = SecondaryText, fontSize = 12.sp)
            recommendedLine(mint.followers)?.let { Text(it, color = SecondaryText, fontSize = 12.sp) }
        }
    }
}

@Composable
private fun SuggestedBadge() {
    val colors = LocalNostrVaultColors.current
    Text(
        "Suggested",
        color = colors.primaryText,
        fontSize = 11.sp,
        fontWeight = FontWeight.SemiBold,
        modifier = Modifier
            .clip(RoundedCornerShape(6.dp))
            .background(colors.primary.copy(alpha = 0.15f))
            .padding(horizontal = 6.dp, vertical = 2.dp),
    )
}

/** "3 people you follow recommend it", or null when nobody does. */
internal fun recommendedLine(n: Int): String? = when {
    n <= 0 -> null
    n == 1 -> "1 person you follow recommends it"
    else -> "%,d people you follow recommend it".format(n)
}

@Composable
private fun PasteMintRow(vm: WalletCashuSetupViewModel, enabled: Boolean) {
    val checking by vm.checking.collectAsState()
    val error by vm.pasteError.collectAsState()
    val clipboard = LocalClipboardManager.current
    val colors = LocalNostrVaultColors.current
    var text by remember { mutableStateOf("") }
    WalletCard {
        WalletSectionLabel("Paste a mint URL")
        OutlinedTextField(
            value = text,
            onValueChange = { text = it; vm.clearPasteError() },
            placeholder = { Text("https://…") },
            singleLine = true,
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri),
            colors = walletFieldColors(colors.primary),
            modifier = Modifier.fillMaxWidth(),
            enabled = enabled,
        )
        Spacer(Modifier.height(8.dp))
        Row {
            OutlinedButton(
                onClick = { clipboard.getText()?.text?.trim()?.let { text = it; vm.clearPasteError() } },
                enabled = enabled && !checking,
            ) { Text("Paste") }
            Spacer(Modifier.weight(1f))
            Button(
                onClick = { vm.checkPasted(text) { text = "" } },
                enabled = enabled && !checking && text.isNotBlank(),
                colors = ButtonDefaults.buttonColors(containerColor = colors.primary, contentColor = OnAccent),
            ) { Text(if (checking) "Checking…" else "Check") }
        }
        error?.let { Text(it, color = MaterialTheme.colorScheme.error, fontSize = 12.sp, modifier = Modifier.padding(top = 6.dp)) }
    }
}
