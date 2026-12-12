package com.nostrvault.ui.screens.wallet

import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import com.nostrvault.service.SharedWalletLink

/**
 * A wallet link shared into Nostr Vault (Minibits' share icon → Nostr Vault,
 * RESEARCH/NV_MINIBITS_NWC_FIT_2026_12_11.md §4.2). With no wallet linked it
 * is tested at once, like Paste link from Minibits. With one linked, it asks
 * first: the shared link would replace it. Nothing is kept unless the wallet
 * answers the test.
 */
@Composable
internal fun WalletSharedLinkPrompt(viewModel: WalletViewModel) {
    val shared by SharedWalletLink.link.collectAsState()
    val state by viewModel.walletState.collectAsState()
    var replace by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(shared) {
        val link = SharedWalletLink.consume() ?: return@LaunchedEffect
        if (state.hasNWC) replace = link else viewModel.connectNwc(link)
    }
    replace?.let { link ->
        AlertDialog(
            onDismissRequest = { replace = null },
            title = { Text("Use the shared wallet?") },
            text = {
                Text(
                    "This link replaces the wallet linked now. Nostr Vault tests it first and keeps it only " +
                        "if the wallet answers.",
                )
            },
            confirmButton = {
                TextButton(onClick = { replace = null; viewModel.connectNwc(link) }) { Text("Use it") }
            },
            dismissButton = { TextButton(onClick = { replace = null }) { Text("Cancel") } },
        )
    }
}
