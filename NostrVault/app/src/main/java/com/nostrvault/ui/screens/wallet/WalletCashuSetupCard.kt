package com.nostrvault.ui.screens.wallet

import androidx.compose.foundation.layout.*
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.tutorials.TutorialCenter
import com.nostrvault.tutorials.TutorialContent
import com.nostrvault.tutorials.TutorialID
import com.nostrvault.tutorials.tutorialAnchor
import com.nostrvault.ui.screens.WalletCaption
import com.nostrvault.ui.screens.WalletSectionLabel
import com.nostrvault.ui.screens.settings.SettingsHelp
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.OnAccent
import com.nostrvault.ui.theme.SecondaryText

/**
 * The built-in wallet's slot before the account has one (D3): one line on
 * what it is and a Set up button that opens [WalletCashuSetupSheet]. Read-only
 * accounts see why they can't. Apple twin: the set-up state of `WalletCashuSlot.swift`.
 */
@Composable
internal fun WalletCashuSetupCard(viewModel: WalletViewModel) {
    val state by viewModel.walletState.collectAsState()
    val colors = LocalNostrVaultColors.current
    var open by remember { mutableStateOf(false) }

    // The Built-in Wallet tutorial starts the first time this card shows.
    val tutorialRevision by TutorialCenter.revision.collectAsState()
    LaunchedEffect(tutorialRevision) {
        TutorialCenter.startIfEligible(TutorialID.BUILT_IN_WALLET, viewModel.activeHexPubkey)
    }

    WalletCard(Modifier.tutorialAnchor(TutorialContent.WALLET_CASHU_SETUP)) {
        WalletSectionLabel("Built-in wallet", SettingsHelp.WALLET_BUILT_IN)
        Text(
            "Keep small amounts of bitcoin in the app, held by a mint you pick.",
            color = SecondaryText,
            fontSize = 13.sp,
        )
        Spacer(Modifier.height(12.dp))
        if (state.canSign) {
            Button(
                onClick = { open = true },
                colors = ButtonDefaults.buttonColors(containerColor = colors.primary, contentColor = OnAccent),
            ) { Text("Set up") }
        } else {
            WalletCaption("This account is view-only. Add its key to set up a wallet.")
        }
    }

    if (open) {
        WalletCashuSetupSheet(
            onDismiss = { open = false },
            onCreated = { note ->
                open = false
                viewModel.cashuSetUp(note)
            },
        )
    }
}
