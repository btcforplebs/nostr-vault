package com.nostrvault.ui.screens.wallet

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.unit.dp
import com.nostrvault.ui.screens.settings.ValueStreamSettingsSection
import com.nostrvault.ui.theme.SecondaryGroupedBg

/**
 * The Wallet screen's body: your lightning address, your own NWC wallet (Zeus first, the only way
 * to add a wallet since the built-in Cashu wallet was removed, Logen
 * 2026-12-11), streaming sats once one is linked, then Zaps. Each block is one card; one
 * tap goes deeper, nothing nests further.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun WalletHome(viewModel: WalletViewModel, onOpenNwc: () -> Unit, modifier: Modifier = Modifier) {
    val state by viewModel.walletState.collectAsState()
    val refreshing by viewModel.refreshing.collectAsState()
    // A wallet link shared in from Zeus' (or Minibits') share icon.
    WalletSharedLinkPrompt(viewModel)
    // Pull to refresh asks a sleeping wallet again ("Open Zeus, then pull to refresh").
    PullToRefreshBox(isRefreshing = refreshing, onRefresh = viewModel::pullToRefresh, modifier = modifier.fillMaxSize()) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            // The profile's lightning address, moved here from Edit Profile
            // (Logen 2026-12-14). First, so the long add-a-wallet steps never bury it.
            WalletLightningAddressCard()
            WalletNwcCard(viewModel, onOpenNwc)
            // Streams from the NWC wallet, so it shows once one is linked.
            if (state.hasNWC) WalletCard { ValueStreamSettingsSection() }
            WalletZapsCard(viewModel)
            Spacer(Modifier.height(16.dp))
        }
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
