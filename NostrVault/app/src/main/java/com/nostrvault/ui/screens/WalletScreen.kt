package com.nostrvault.ui.screens

import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.google.zxing.BarcodeFormat
import com.journeyapps.barcodescanner.BarcodeEncoder
import com.nostrvault.ui.screens.settings.InfoButton
import com.nostrvault.ui.screens.settings.SettingsHelp
import com.nostrvault.ui.screens.wallet.WalletHome
import com.nostrvault.ui.screens.wallet.WalletViewModel
import com.nostrvault.ui.theme.*

/**
 * The one Wallet screen (wallet plan §2a). The Profile wallet pill and
 * Settings › "Wallet & Zaps" both open it, whole: the built-in wallet, your
 * NWC wallet and the Zaps card ([WalletHome]). The NWC wallet's send,
 * receive and history are one tap deeper ([com.nostrvault.ui.screens.wallet.WalletNwcScreen]).
 * Apple twin: `WalletHomeView` in the Profile sheet.
 */
@Composable
fun WalletScreen(
    onBack: () -> Unit,
    onOpenNwc: () -> Unit,
    viewModel: WalletViewModel = hiltViewModel(),
) {
    WalletScaffold("Wallet", onBack, viewModel) { padding ->
        WalletHome(viewModel, onOpenNwc, Modifier.padding(padding))
    }
}

/** A wallet page: back arrow, title, and payment results in the lane (docs/pills.md). */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun WalletScaffold(
    title: String,
    onBack: () -> Unit,
    viewModel: WalletViewModel,
    content: @Composable (PaddingValues) -> Unit,
) {
    val error by viewModel.error.collectAsState()
    val message by viewModel.message.collectAsState()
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
                title = { Text(title, fontWeight = FontWeight.Bold) },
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
        content = content,
    )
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
