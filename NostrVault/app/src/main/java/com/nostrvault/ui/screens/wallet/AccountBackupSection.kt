package com.nostrvault.ui.screens.wallet

import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.google.zxing.BarcodeFormat
import com.journeyapps.barcodescanner.BarcodeEncoder
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.relay.HavenConfig
import com.nostrvault.service.LNURLPayResponse
import com.nostrvault.service.LNURLService
import com.nostrvault.service.LNURLWithdrawResponse
import com.nostrvault.service.NWCService
import com.nostrvault.service.NWCException
import com.nostrvault.service.NWCWalletException
import com.nostrvault.service.NostrService
import com.nostrvault.service.NwcBackupService
import com.nostrvault.data.model.NwcBackup
import com.nostrvault.service.ZapHistoryService
import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.util.ZapDetail
import kotlinx.coroutines.CancellationException
import com.nostrvault.ui.screens.wallet.WalletLightningTab
import com.nostrvault.ui.screens.settings.InfoButton
import com.nostrvault.ui.screens.settings.SettingsHelp
import com.nostrvault.ui.theme.*
import com.nostrvault.util.Bolt11
import com.nostrvault.util.WalletTransaction
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import javax.inject.Inject
import com.nostrvault.ui.screens.WalletCaption
import com.nostrvault.ui.screens.WalletSectionLabel

/** The wallet saved on the Nostr account: offer, switch, signer load, remove. iOS accountBackupSection. */
@Composable
internal fun AccountBackupSection(viewModel: WalletViewModel, current: String) {
    val status by viewModel.backupStatus.collectAsState()
    val busy by viewModel.backupBusy.collectAsState()
    val error by viewModel.backupError.collectAsState()
    val colors = LocalNostrVaultColors.current
    val day = status.savedAt?.let {
        java.text.DateFormat.getDateInstance(java.text.DateFormat.MEDIUM).format(java.util.Date(it * 1000))
    }.orEmpty()

    @Composable
    fun SaveSwitch(on: Boolean) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("Save wallet to my Nostr account", color = PrimaryText, fontSize = 15.sp, modifier = Modifier.weight(1f))
            Switch(
                checked = on,
                onCheckedChange = viewModel::setSaveToAccount,
                enabled = !busy,
                colors = SwitchDefaults.colors(checkedThumbColor = OnAccent, checkedTrackColor = colors.primary),
            )
        }
    }

    /** Saving needs no read: a slot this device can't read can still be replaced by the wallet in use. */
    @Composable
    fun ReplaceButton() {
        if (current.isNotEmpty()) {
            OutlinedButton(onClick = { viewModel.setSaveToAccount(true) }, enabled = !busy) { Text("Save this wallet instead") }
        }
    }

    Spacer(Modifier.height(12.dp))
    Row(verticalAlignment = Alignment.CenterVertically) {
        WalletSectionLabel("Your Nostr account")
        if (busy) {
            Spacer(Modifier.width(8.dp))
            CircularProgressIndicator(modifier = Modifier.size(16.dp), strokeWidth = 2.dp)
        }
    }
    when (val s = status) {
        NwcBackup.Status.Unknown -> {
            WalletCaption("Couldn't check your Nostr account for a saved wallet.")
            OutlinedButton(onClick = { viewModel.refreshBackupStatus(askSigner = false) }) { Text("Check again") }
        }
        NwcBackup.Status.Empty -> {
            if (current.isNotEmpty()) SaveSwitch(on = false) else WalletCaption("No wallet saved on your Nostr account.")
            // One relay's answer decides "empty"; a slower one may still hold a wallet.
            OutlinedButton(onClick = { viewModel.refreshBackupStatus(askSigner = false) }, enabled = !busy) { Text("Check again") }
        }
        is NwcBackup.Status.Saved -> if (current.isEmpty()) {
            WalletCaption("Saved $day. It may have come from Nostr Vault on another device or from Wisp.")
            OutlinedButton(onClick = viewModel::useSavedWallet) { Text("Use saved wallet") }
        } else {
            SaveSwitch(on = s.uri == current)
            if (s.uri != current) WalletCaption("Your account holds a different wallet, saved $day. Turning this on replaces it.")
        }
        is NwcBackup.Status.NeedsSigner -> {
            WalletCaption("A wallet is saved on your Nostr account ($day). Your signer has to open it.")
            OutlinedButton(onClick = { viewModel.refreshBackupStatus(askSigner = true) }, enabled = !busy) { Text("Load with signer") }
            ReplaceButton()
        }
        is NwcBackup.Status.Unreadable -> {
            WalletCaption("A wallet is saved on your Nostr account ($day), but this device can't read it.")
            OutlinedButton(onClick = { viewModel.refreshBackupStatus(askSigner = true) }, enabled = !busy) { Text("Try again") }
            ReplaceButton()
        }
    }
    // Offered whenever a wallet may be on the account: removing needs no proof it is there.
    if (status.offersRemove(current)) {
        TextButton(onClick = { viewModel.setSaveToAccount(false) }, enabled = !busy) {
            Text("Remove from my account", color = MaterialTheme.colorScheme.error)
        }
    }
    WalletCaption("Stored encrypted to your key (NIP-44) on your relays, so Nostr Vault on your other devices, or Wisp, can use it. Anyone who has your key can read it and spend from this wallet.")
    error?.let { Text(it, color = MaterialTheme.colorScheme.error, fontSize = 12.sp) }
}

