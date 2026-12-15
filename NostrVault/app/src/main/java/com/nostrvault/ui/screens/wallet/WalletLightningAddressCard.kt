package com.nostrvault.ui.screens.wallet

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.service.WalletLightningAddress
import com.nostrvault.ui.components.rememberCanSign
import com.nostrvault.ui.screens.WalletCaption
import com.nostrvault.ui.screens.WalletSectionLabel
import com.nostrvault.ui.screens.walletFieldColors
import com.nostrvault.ui.theme.*

/**
 * Your profile's lightning address (kind 0 `lud16`) on the Wallet screen,
 * the screen the top-left lightning button opens. It moved here from Edit
 * Profile (Logen 2026-12-14). Save publishes your kind 0 with only `lud16`
 * changed, through Edit Profile's own publish ([WalletLightningAddressViewModel.save]).
 * Read-only accounts see the address, not the field. Apple twin: the
 * lightning address row in `WalletHomeView`.
 */
@Composable
internal fun WalletLightningAddressCard(viewModel: WalletLightningAddressViewModel = hiltViewModel()) {
    val canSign = rememberCanSign()
    val profiles by viewModel.profiles.collectAsState()
    val account by viewModel.account.collectAsState()
    val saving by viewModel.saving.collectAsState()
    val saved by viewModel.fieldSaved.collectAsState()
    val error by viewModel.fieldError.collectAsState()
    val current = profiles[account]?.lud16?.trim().orEmpty()
    val colors = LocalNostrVaultColors.current
    // Follows the profile until the person types; reset when the account or its address changes.
    var typed by remember(account, current) { mutableStateOf(current) }
    LaunchedEffect(account) { viewModel.refresh(account) }

    WalletCard {
        WalletSectionLabel(WalletLightningAddress.FIELD_TITLE)
        if (!canSign) {
            Text(current.ifEmpty { "—" }, color = PrimaryText, fontSize = 15.sp)
            WalletCaption(WalletLightningAddress.FIELD_READ_ONLY)
            return@WalletCard
        }
        OutlinedTextField(
            value = typed,
            onValueChange = {
                typed = it
                viewModel.fieldEdited()
            },
            placeholder = { Text(WalletLightningAddress.FIELD_PLACEHOLDER, color = SecondaryText) },
            singleLine = true,
            enabled = !saving,
            keyboardOptions = KeyboardOptions(
                capitalization = KeyboardCapitalization.None,
                autoCorrectEnabled = false,
                keyboardType = KeyboardType.Email,
                imeAction = ImeAction.Done,
            ),
            colors = walletFieldColors(colors.primary),
            modifier = Modifier.fillMaxWidth(),
        )
        WalletCaption(WalletLightningAddress.FIELD_CAPTION)
        Spacer(Modifier.height(10.dp))
        Button(
            onClick = { viewModel.save(account, typed) },
            enabled = !saving && account.isNotEmpty() && typed.trim() != current,
            colors = ButtonDefaults.buttonColors(containerColor = colors.primary, contentColor = OnAccent),
            modifier = Modifier.fillMaxWidth(),
        ) {
            if (saving) {
                CircularProgressIndicator(Modifier.size(14.dp), strokeWidth = 2.dp, color = OnAccent)
                Spacer(Modifier.width(6.dp))
            }
            Text(if (saving) WalletLightningAddress.SAVING else WalletLightningAddress.FIELD_SAVE)
        }
        saved?.let { address ->
            Spacer(Modifier.height(8.dp))
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Filled.CheckCircle, contentDescription = null, tint = SuccessGreen, modifier = Modifier.size(16.dp))
                Spacer(Modifier.width(6.dp))
                Text(WalletLightningAddress.fieldSaved(address), color = SuccessGreen, fontSize = 13.sp, fontWeight = FontWeight.Medium)
            }
        }
        error?.let {
            Spacer(Modifier.height(6.dp))
            Text(it, color = MaterialTheme.colorScheme.error, fontSize = 12.sp)
        }
    }
}
