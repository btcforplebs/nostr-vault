package com.nostrvault.ui.screens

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
import com.nostrvault.ui.screens.wallet.WalletViewModel
import com.nostrvault.ui.screens.wallet.AccountBackupSection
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


private enum class WalletTab(val label: String) { LIGHTNING("Lightning"), SETTINGS("Settings") }

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun WalletScreen(
    onBack: () -> Unit,
    onNoteClick: (String) -> Unit = {},
    // Settings > Wallet opens only the settings, as iOS WalletSettingsView;
    // sending stays behind Profile.
    settingsOnly: Boolean = false,
    viewModel: WalletViewModel = hiltViewModel(),
) {
    var selectedTab by remember { mutableStateOf(WalletTab.LIGHTNING) }
    val error by viewModel.error.collectAsState()
    val message by viewModel.message.collectAsState()
    // Payments report in the lane, not a Snackbar (docs/pills.md).
    val lane = com.nostrvault.ui.notification.LocalNotificationManager.current
    LaunchedEffect(error, message) {
        if (error == null && message == null) return@LaunchedEffect
        error?.let { lane.showError(it) }
        message?.let { lane.showToast(it) }
        viewModel.clearMessages()
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Wallet", fontWeight = FontWeight.Bold) },
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(NostrVaultIcons.Back, contentDescription = "Back")
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = WindowBackground,
                    titleContentColor = PrimaryText,
                    navigationIconContentColor = PrimaryText,
                ),
            )
        },
        containerColor = WindowBackground,
    ) { padding ->
        if (settingsOnly) {
            Column(modifier = Modifier.fillMaxSize().padding(padding)) { WalletSettingsTab(viewModel) }
            return@Scaffold
        }
        Column(modifier = Modifier.fillMaxSize().padding(padding)) {
            TabRow(
                selectedTabIndex = selectedTab.ordinal,
                containerColor = WindowBackground,
                contentColor = LocalNostrVaultColors.current.primary,
            ) {
                WalletTab.entries.forEach { tab ->
                    Tab(
                        selected = selectedTab == tab,
                        onClick = { selectedTab = tab },
                        text = { Text(tab.label) },
                    )
                }
            }

            when (selectedTab) {
                WalletTab.LIGHTNING -> WalletLightningTab(
                    viewModel,
                    onNoteClick,
                    onConnectWallet = { selectedTab = WalletTab.SETTINGS },
                )
                WalletTab.SETTINGS -> WalletSettingsTab(viewModel)
            }
        }
    }
}

@Composable
private fun WalletSettingsTab(viewModel: WalletViewModel) {
    val config by viewModel.config.collectAsState()
    val colors = LocalNostrVaultColors.current

    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(16.dp),
    ) {
        WalletSectionLabel("Nostr Wallet Connect (NWC)", SettingsHelp.WALLET_NWC)
        OutlinedTextField(
            value = config.nwcURI ?: "",
            onValueChange = viewModel::setNwcUri,
            placeholder = { Text("nostr+walletconnect://…") },
            modifier = Modifier.fillMaxWidth(),
            minLines = 2,
            colors = walletFieldColors(colors.primary),
        )
        WalletCaption("Connect a Lightning wallet to send zaps and use the Lightning tab.")

        val backupChecked by viewModel.backupChecked.collectAsState()
        if (backupChecked) AccountBackupSection(viewModel, config.nwcURI?.trim().orEmpty())

        if (!config.nwcURI.isNullOrBlank()) {
            Spacer(Modifier.height(8.dp))
            var zapText by remember(config.defaultZapAmount) { mutableStateOf(config.defaultZapAmount.toString()) }
            OutlinedTextField(
                value = zapText,
                onValueChange = { t -> zapText = t.filter { it.isDigit() }; zapText.toIntOrNull()?.let(viewModel::setDefaultZap) },
                label = { Text("Default Zap Amount (sats)") },
                trailingIcon = { InfoButton(SettingsHelp.WALLET_DEFAULT_ZAP) },
                singleLine = true,
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                modifier = Modifier.fillMaxWidth(),
                colors = walletFieldColors(colors.primary),
            )
        }

        // Streaming sats while listening (F4 S1): its own section, from the built-in wallet.
        Spacer(Modifier.height(24.dp))
        com.nostrvault.ui.screens.settings.ValueStreamSettingsSection()

        Spacer(Modifier.height(32.dp))
    }
}

// ── Shared wallet UI helpers (used by the Lightning tab file) ──

@Composable
internal fun WalletQr(content: String) {
    val bitmap = remember(content) {
        runCatching {
            BarcodeEncoder().encodeBitmap(content, BarcodeFormat.QR_CODE, 480, 480)
        }.getOrNull()
    }
    if (bitmap != null) {
        Image(
            bitmap = bitmap.asImageBitmap(),
            contentDescription = "QR code",
            modifier = Modifier.size(220.dp),
        )
    }
}

@Composable
internal fun WalletSectionLabel(text: String, help: SettingsHelp? = null) {
    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(bottom = 8.dp)) {
        Text(
            text = text.uppercase(),
            color = SecondaryText,
            fontSize = 12.sp,
            fontWeight = FontWeight.SemiBold,
            letterSpacing = 1.sp,
        )
        if (help != null) InfoButton(help)
    }
}

@Composable
internal fun WalletCaption(text: String) {
    Text(text = text, color = SecondaryText, fontSize = 12.sp, modifier = Modifier.padding(top = 6.dp))
}

@Composable
internal fun walletFieldColors(primary: androidx.compose.ui.graphics.Color) = OutlinedTextFieldDefaults.colors(
    focusedTextColor = PrimaryText,
    unfocusedTextColor = PrimaryText,
    cursorColor = primary,
    focusedBorderColor = primary,
)
