package com.nostrvault.ui.screens.wallet

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.unit.dp
import com.nostrvault.ui.theme.SecondaryGroupedBg

/**
 * The Wallet screen's body, in Logen's order (wallet plan §2b): the built-in
 * Cashu wallet, your own NWC wallet, then Zaps. Each block is one card; one
 * tap goes deeper, nothing nests further.
 */
@Composable
fun WalletHome(viewModel: WalletViewModel, onOpenNwc: () -> Unit, modifier: Modifier = Modifier) {
    val state by viewModel.walletState.collectAsState()
    Column(
        modifier = modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        // The built-in wallet, or its Set up card until this account has one (D3).
        if (state.hasCashu) WalletCashuSlot(viewModel) else WalletCashuSetupCard(viewModel)
        WalletNwcCard(viewModel, onOpenNwc)
        WalletZapsCard(viewModel)
        Spacer(Modifier.height(16.dp))
    }
}

/** One top-level block of the Wallet screen. */
@Composable
internal fun WalletCard(modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) {
    Column(
        modifier = modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(12.dp))
            .background(SecondaryGroupedBg)
            .padding(16.dp),
        content = content,
    )
}
