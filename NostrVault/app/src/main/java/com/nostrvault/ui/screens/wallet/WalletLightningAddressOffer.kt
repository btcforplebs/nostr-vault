package com.nostrvault.ui.screens.wallet

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Bolt
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.service.WalletLightningAddress
import com.nostrvault.ui.components.rememberCanSign
import com.nostrvault.ui.theme.*

/**
 * Under the balance on the linked wallet card: offers the wallet link's own
 * lightning address (`lud16=`, Zeus adds it by default) as your profile's.
 * Only Use it publishes; Not now hides it for this account and address.
 * Hidden for read-only accounts and when the profile already shows it.
 * Apple twin: `WalletLightningAddressOffer.swift`.
 */
@Composable
internal fun WalletLightningAddressOffer(viewModel: WalletLightningAddressViewModel = hiltViewModel()) {
    val canSign = rememberCanSign()
    val config by viewModel.config.collectAsState()
    val profiles by viewModel.profiles.collectAsState()
    val account by viewModel.account.collectAsState()
    val dismissed by viewModel.dismissed.collectAsState()
    val saving by viewModel.saving.collectAsState()
    val saved by viewModel.saved.collectAsState()
    val error by viewModel.error.collectAsState()
    val current = profiles[account]?.lud16

    saved?.let { address ->
        Spacer(Modifier.height(10.dp))
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Filled.CheckCircle, contentDescription = null, tint = SuccessGreen, modifier = Modifier.size(16.dp))
            Spacer(Modifier.width(6.dp))
            Text(WalletLightningAddress.saved(address), color = SuccessGreen, fontSize = 13.sp, fontWeight = FontWeight.Medium)
        }
        return
    }
    if (!canSign) return
    val address = WalletLightningAddress.offer(config.nwcURI, current, dismissed, account) ?: return
    val colors = LocalNostrVaultColors.current

    Spacer(Modifier.height(10.dp))
    Column(
        Modifier
            .fillMaxWidth()
            .background(ZapOrange.copy(alpha = 0.10f), RoundedCornerShape(12.dp))
            .padding(12.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Filled.Bolt, contentDescription = null, tint = ZapOrange, modifier = Modifier.size(18.dp))
            Spacer(Modifier.width(6.dp))
            Text(WalletLightningAddress.TITLE, color = PrimaryText, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
        }
        Spacer(Modifier.height(6.dp))
        Text(WalletLightningAddress.message(address, current), color = SecondaryText, fontSize = 13.sp)
        Spacer(Modifier.height(10.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Button(
                onClick = { viewModel.use(account, address) },
                enabled = !saving,
                colors = ButtonDefaults.buttonColors(containerColor = colors.primary, contentColor = OnAccent),
                modifier = Modifier.weight(1f),
            ) {
                if (saving) {
                    CircularProgressIndicator(Modifier.size(14.dp), strokeWidth = 2.dp, color = OnAccent)
                    Spacer(Modifier.width(6.dp))
                }
                Text(if (saving) WalletLightningAddress.SAVING else WalletLightningAddress.USE)
            }
            OutlinedButton(
                onClick = { viewModel.dismiss(account, address) },
                enabled = !saving,
                modifier = Modifier.weight(1f),
            ) { Text(WalletLightningAddress.NOT_NOW, color = colors.primaryText) }
        }
        error?.let {
            Spacer(Modifier.height(6.dp))
            Text(it, color = MaterialTheme.colorScheme.error, fontSize = 12.sp)
        }
    }
}
