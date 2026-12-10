package com.nostrvault.ui.screens.wallet

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.service.WalletState
import com.nostrvault.service.cashu.ZapWallet
import com.nostrvault.ui.screens.WalletCaption
import com.nostrvault.ui.screens.WalletSectionLabel
import com.nostrvault.ui.screens.settings.SettingsHelp
import com.nostrvault.ui.screens.walletFieldColors
import com.nostrvault.ui.theme.*

/** The one-tap amounts on the Zaps card; anything else is Custom. */
internal val ZAP_PRESETS = listOf(21, 100, 500, 1_000)

/** "1K" for 1,000, the number itself below that. */
internal fun zapPresetLabel(sats: Int): String = if (sats >= 1_000 && sats % 1_000 == 0) "${sats / 1_000}K" else "$sats"

/** The line under "Pay zaps from" when only one wallet can pay (no picker). */
internal fun payerLine(state: WalletState): String? = when (state.payer) {
    ZapWallet.NWC -> "Pays from: your NWC wallet"
    ZapWallet.CASHU -> "Pays from: built-in wallet"
    null -> null
}

/**
 * Zaps (wallet plan §2b block 3): the "Zap buttons on posts" switch that
 * replaced Appearance › Post buttons, the default amount, and "Pay zaps from"
 * (a picker only when both wallets exist). With no wallet the card is greyed,
 * so people still learn where zaps live. Apple twin: `WalletZapsCard.swift`.
 */
@Composable
internal fun WalletZapsCard(viewModel: WalletViewModel) {
    val state by viewModel.walletState.collectAsState()
    val config by viewModel.config.collectAsState()
    val colors = LocalNostrVaultColors.current
    val enabled = state.hasWallet

    WalletCard {
        WalletSectionLabel("Zaps")
        if (!enabled) {
            Text("Connect a wallet to zap.", color = SecondaryText, fontSize = 13.sp)
            Spacer(Modifier.height(8.dp))
        }
        Column(Modifier.alpha(if (enabled) 1f else 0.45f)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text("Zap buttons on posts", color = PrimaryText, fontSize = 15.sp)
                    Text("Profile zaps are always there.", color = SecondaryText, fontSize = 12.sp)
                }
                Switch(
                    checked = enabled && config.zapButtonsOn(),
                    onCheckedChange = viewModel::setZapButtons,
                    enabled = enabled,
                    colors = SwitchDefaults.colors(checkedThumbColor = OnAccent, checkedTrackColor = colors.primary),
                )
            }

            Spacer(Modifier.height(16.dp))
            DefaultAmount(config.defaultZapAmount, enabled, viewModel::setDefaultZap)

            if (enabled) {
                Spacer(Modifier.height(16.dp))
                Text("Pay zaps from", color = PrimaryText, fontSize = 15.sp)
                if (state.hasNWC && state.hasCashu) {
                    PayerOption("Built-in wallet", state.payer == ZapWallet.CASHU) { viewModel.setPayer(ZapWallet.CASHU) }
                    PayerOption("Your NWC wallet", state.payer == ZapWallet.NWC) { viewModel.setPayer(ZapWallet.NWC) }
                } else {
                    payerLine(state)?.let { Text(it, color = SecondaryText, fontSize = 13.sp) }
                }
            }
        }
    }
}

@Composable
private fun DefaultAmount(current: Int, enabled: Boolean, onSet: (Int) -> Unit) {
    val colors = LocalNostrVaultColors.current
    var custom by remember { mutableStateOf(current !in ZAP_PRESETS) }
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text("Default amount", color = PrimaryText, fontSize = 15.sp)
        com.nostrvault.ui.screens.settings.InfoButton(SettingsHelp.WALLET_DEFAULT_ZAP)
    }
    Spacer(Modifier.height(6.dp))
    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        ZAP_PRESETS.forEach { sats ->
            FilterChip(
                selected = !custom && current == sats,
                onClick = { custom = false; onSet(sats) },
                label = { Text(zapPresetLabel(sats)) },
                enabled = enabled,
            )
        }
        FilterChip(
            selected = custom,
            onClick = { custom = true },
            label = { Text("Custom") },
            enabled = enabled,
        )
    }
    if (custom && enabled) {
        var text by remember(current) { mutableStateOf(current.toString()) }
        OutlinedTextField(
            value = text,
            onValueChange = { t -> text = t.filter { it.isDigit() }.take(9); text.toIntOrNull()?.let(onSet) },
            label = { Text("Sats") },
            singleLine = true,
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
            modifier = Modifier.fillMaxWidth(),
            colors = walletFieldColors(colors.primary),
        )
    }
    WalletCaption("Sent with one tap. Long-press a zap button to pick another amount.")
}

@Composable
private fun PayerOption(label: String, selected: Boolean, onClick: () -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .selectable(selected = selected, onClick = onClick, role = Role.RadioButton),
    ) {
        RadioButton(selected = selected, onClick = null)
        Spacer(Modifier.width(8.dp))
        Text(label, color = PrimaryText, fontSize = 14.sp)
    }
}
