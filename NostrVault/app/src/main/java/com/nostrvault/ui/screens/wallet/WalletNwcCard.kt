package com.nostrvault.ui.screens.wallet

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.journeyapps.barcodescanner.ScanContract
import com.journeyapps.barcodescanner.ScanOptions
import com.nostrvault.data.model.NwcBackup
import com.nostrvault.service.WalletAppText
import com.nostrvault.tutorials.TutorialCenter
import com.nostrvault.tutorials.TutorialContent
import com.nostrvault.tutorials.TutorialID
import com.nostrvault.tutorials.tutorialAnchor
import com.nostrvault.ui.screens.WalletCaption
import com.nostrvault.ui.screens.WalletSectionLabel
import com.nostrvault.ui.screens.settings.SettingsHelp
import com.nostrvault.ui.screens.walletFieldColors
import com.nostrvault.ui.theme.*

/**
 * Your own wallet over Nostr Wallet Connect (wallet plan §2b block 2). With
 * no link: Zeus first (Recommended, Get Zeus, Connect Zeus, Keep Zeus
 * listening), one field with Paste, Scan QR and Connect, which tests the link
 * before keeping it, then "Other wallets" for any other NWC wallet. With a link: where it talks, the balance, and one tap to
 * send, receive and the history ([WalletNwcScreen]). Apple twin:
 * `WalletNWCCard.swift`.
 */
@Composable
internal fun WalletNwcCard(viewModel: WalletViewModel, onOpenNwc: () -> Unit) {
    val state by viewModel.walletState.collectAsState()
    WalletCard(Modifier.tutorialAnchor(TutorialContent.WALLET_EMPTY)) {
        if (state.hasNWC) {
            WalletSectionLabel("Your own wallet (NWC)", SettingsHelp.WALLET_NWC)
            LinkedWallet(viewModel, onOpenNwc)
        } else {
            // NWC is the only way to add a wallet: Zeus first, then any other.
            WalletSectionLabel("Add a wallet", SettingsHelp.WALLET_NWC)
            WalletZeusSection()
            Spacer(Modifier.height(16.dp))
            Text("Connect Zeus", color = PrimaryText, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
            Spacer(Modifier.height(4.dp))
            ZeusConnectSteps()
            Spacer(Modifier.height(12.dp))
            ZeusPersistentModeCard()
            Spacer(Modifier.height(12.dp))
            ConnectWallet(viewModel)
            Spacer(Modifier.height(16.dp))
            HorizontalDivider(color = SecondaryText.copy(alpha = 0.15f))
            Spacer(Modifier.height(16.dp))
            OtherWalletSection()
        }
    }
}

@Composable
private fun LinkedWallet(viewModel: WalletViewModel, onOpenNwc: () -> Unit) {
    val balance by viewModel.lightningBalance.collectAsState()
    val config by viewModel.config.collectAsState()
    val colors = LocalNostrVaultColors.current
    val host = remember(config.nwcURI) { viewModel.nwcRelayHost() }
    Row(verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text("Spendable", color = SecondaryText, fontSize = 12.sp)
            Text(
                text = balance?.let { "%,d sats".format(it) } ?: "—",
                color = PrimaryText,
                fontSize = 24.sp,
                fontWeight = FontWeight.Bold,
                fontFamily = FontFamily.Monospace,
            )
            host?.let { Text("Connected via $it", color = SecondaryText, fontSize = 12.sp) }
        }
        TextButton(onClick = viewModel::refreshBalance) { Text("Refresh", color = colors.primaryText) }
    }
    WalletBalanceNote(viewModel)
    // M10: the link's own lightning address, offered for the profile; only Use it publishes.
    WalletLightningAddressOffer()
    Spacer(Modifier.height(12.dp))
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Button(
            onClick = onOpenNwc,
            colors = ButtonDefaults.buttonColors(containerColor = colors.primary, contentColor = OnAccent),
            modifier = Modifier.weight(1f),
        ) { Text("Send") }
        Button(
            onClick = onOpenNwc,
            colors = ButtonDefaults.buttonColors(containerColor = colors.primary, contentColor = OnAccent),
            modifier = Modifier.weight(1f),
        ) { Text("Receive") }
    }
    TextButton(onClick = onOpenNwc) { Text("History and connection", color = colors.primaryText) }
}

@Composable
private fun ConnectWallet(viewModel: WalletViewModel) {
    val colors = LocalNostrVaultColors.current
    val clipboard = LocalClipboardManager.current
    val connecting by viewModel.connecting.collectAsState()
    val error by viewModel.connectError.collectAsState()
    val backup by viewModel.backupStatus.collectAsState()
    var link by remember { mutableStateOf("") }
    val scanner = rememberLauncherForActivityResult(ScanContract()) { result ->
        result.contents?.trim()?.takeIf { it.isNotEmpty() }?.let { link = it; viewModel.clearConnectError() }
    }

    // The Wallet Connect tutorial starts the first time the wallet opens with
    // nothing linked; its cards point at this card and the Paste button.
    val tutorialRevision by TutorialCenter.revision.collectAsState()
    LaunchedEffect(tutorialRevision) {
        TutorialCenter.startIfEligible(TutorialID.WALLET_CONNECT, viewModel.activeHexPubkey)
    }

    val connectingApp by viewModel.connectingApp.collectAsState()
    Button(
        onClick = {
            // One tap: paste what Zeus' copy icon put on the clipboard and test it.
            val clip = clipboard.getText()?.text?.trim()
            viewModel.pasteAndConnect(clip) { link = "" }
        },
        enabled = !connecting,
        colors = ButtonDefaults.buttonColors(containerColor = colors.primary, contentColor = OnAccent),
        modifier = Modifier.fillMaxWidth().tutorialAnchor(TutorialContent.WALLET_CONNECT_BUTTON),
    ) { Text("Paste link from Zeus") }
    if (connecting) {
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(top = 8.dp)) {
            CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp, color = colors.primary)
            Spacer(Modifier.width(8.dp))
            Text(
                WalletAppText.checking(connectingApp),
                color = SecondaryText,
                fontSize = 13.sp,
            )
        }
    }
    error?.let { Text(it, color = MaterialTheme.colorScheme.error, fontSize = 12.sp, modifier = Modifier.padding(top = 6.dp)) }
    Spacer(Modifier.height(12.dp))
    Text("Or paste or scan a link", color = SecondaryText, fontSize = 12.sp)
    Spacer(Modifier.height(4.dp))
    OutlinedTextField(
        value = link,
        onValueChange = { link = it; viewModel.clearConnectError() },
        placeholder = { Text("nostr+walletconnect://…") },
        modifier = Modifier.fillMaxWidth(),
        minLines = 2,
        maxLines = 4,
        enabled = !connecting,
        keyboardOptions = KeyboardOptions(
            capitalization = KeyboardCapitalization.None,
            autoCorrectEnabled = false,
            keyboardType = KeyboardType.Uri,
        ),
        colors = walletFieldColors(colors.primary),
    )
    Spacer(Modifier.height(8.dp))
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        OutlinedButton(
            onClick = { clipboard.getText()?.text?.trim()?.let { link = it; viewModel.clearConnectError() } },
            enabled = !connecting,
        ) { Text("Paste") }
        OutlinedButton(
            onClick = {
                scanner.launch(
                    ScanOptions().apply {
                        setDesiredBarcodeFormats(ScanOptions.QR_CODE)
                        setPrompt("Scan your wallet's connection code")
                        setBeepEnabled(false)
                        setOrientationLocked(true)
                    }
                )
            },
            enabled = !connecting,
        ) { Text("Scan QR") }
        Spacer(Modifier.weight(1f))
        Button(
            onClick = { viewModel.connectNwc(link) { link = "" } },
            enabled = !connecting && link.isNotBlank(),
            colors = ButtonDefaults.buttonColors(containerColor = colors.primary, contentColor = OnAccent),
        ) { Text(if (connecting) "Connecting…" else "Connect") }
    }
    WalletCaption("With your own wallet, Nostr Vault never holds the money. It asks your wallet to pay, and your wallet does.")

    // A wallet saved on this Nostr account (from another device or Wisp).
    if (backup is NwcBackup.Status.Saved) {
        Spacer(Modifier.height(8.dp))
        OutlinedButton(onClick = viewModel::useSavedWallet, enabled = !connecting) {
            Text("Use the wallet saved on my Nostr account")
        }
    }
}
