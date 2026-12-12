package com.nostrvault.ui.screens.wallet

import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.ui.components.DestructiveConfirmDialog
import com.nostrvault.ui.screens.WalletCaption
import com.nostrvault.ui.screens.WalletScaffold
import com.nostrvault.ui.screens.WalletSectionLabel
import com.nostrvault.ui.theme.PrimaryText

/**
 * One tap deeper from the Wallet screen's NWC card: send, receive and history
 * ([WalletLightningTab]), then the connection (with Disconnect) and "Save
 * wallet to my Nostr account". Leaves by itself once the link is gone.
 * Apple twin: `WalletSettingsView` (connection + backup) under the sheet.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun WalletNwcScreen(
    onBack: () -> Unit,
    onNoteClick: (String) -> Unit,
    viewModel: WalletViewModel = hiltViewModel(),
) {
    val config by viewModel.config.collectAsState()
    val linked = !config.nwcURI.isNullOrBlank()
    LaunchedEffect(linked) { if (!linked) onBack() }

    val refreshing by viewModel.refreshing.collectAsState()
    WalletScaffold("Your NWC wallet", onBack, viewModel) { padding ->
        PullToRefreshBox(
            isRefreshing = refreshing,
            onRefresh = viewModel::pullToRefresh,
            modifier = Modifier.fillMaxSize().padding(padding),
        ) {
            WalletLightningTab(viewModel, onNoteClick) {
                Spacer(Modifier.height(28.dp))
                ConnectionSection(viewModel)
                val backupChecked by viewModel.backupChecked.collectAsState()
                if (backupChecked) AccountBackupSection(viewModel, config.nwcURI?.trim().orEmpty())
            }
        }
    }
}

@Composable
private fun ConnectionSection(viewModel: WalletViewModel) {
    val config by viewModel.config.collectAsState()
    val host = remember(config.nwcURI) { viewModel.nwcRelayHost() }
    var confirm by remember { mutableStateOf(false) }
    WalletSectionLabel("Connection")
    host?.let { Text("Relay: $it", color = PrimaryText, fontSize = 14.sp) }
    TextButton(onClick = { confirm = true }) {
        Text("Disconnect", color = MaterialTheme.colorScheme.error)
    }
    WalletCaption("Disconnecting forgets the link on this phone. Your wallet and its money stay where they are.")
    if (confirm) {
        DestructiveConfirmDialog(
            title = "Disconnect wallet",
            consequence = "Nostr Vault stops using this wallet on this phone. To use it again, paste " +
                "or scan its link. A copy saved on your Nostr account stays there.",
            confirmLabel = "Disconnect",
            onConfirm = viewModel::disconnectNwc,
            onDismiss = { confirm = false },
        )
    }
}
