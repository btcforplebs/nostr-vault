package com.nostrvault.ui.screens.wallet

import androidx.compose.foundation.layout.*
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.ui.screens.WalletCaption
import com.nostrvault.ui.screens.WalletSectionLabel
import com.nostrvault.ui.screens.settings.ValueStreamSettingsSection
import com.nostrvault.ui.theme.PrimaryText

/**
 * The built-in (Cashu) wallet's place on the Wallet screen. For now it shows
 * only the balance of a wallet that already exists on this device, plus
 * "Stream sats while listening", which pays from it. Send, Receive, mints and
 * Set up come with step D3, which fills this slot. Apple twin:
 * `WalletCashuSlot.swift`.
 */
@Composable
internal fun WalletCashuSlot(viewModel: WalletViewModel) {
    val balance by viewModel.cashuBalance.collectAsState()
    WalletCard {
        WalletSectionLabel("Built-in wallet")
        Text(
            text = balance?.let { "%,d sats".format(it) } ?: "—",
            color = PrimaryText,
            fontSize = 24.sp,
            fontWeight = FontWeight.Bold,
            fontFamily = FontFamily.Monospace,
        )
        WalletCaption("Small amounts held in the app, on this device.")
        Spacer(Modifier.height(16.dp))
        ValueStreamSettingsSection()
    }
}
