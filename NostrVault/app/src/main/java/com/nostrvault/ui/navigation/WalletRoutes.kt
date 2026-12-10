package com.nostrvault.ui.navigation

import androidx.navigation.NavGraphBuilder
import androidx.navigation.NavHostController
import androidx.navigation.compose.composable
import com.nostrvault.ui.screens.*

/**
 * The wallet, lifted from [NostrVaultNavHost], and the on-chain page with its
 * sweep, which only Settings > Advanced opens.
 */
internal fun NavGraphBuilder.walletRoutes(
    navController: NavHostController,
) {
    // ── Wallet ────────────────────────────────────────────
    // One screen for the Profile pill and Settings › "Wallet & Zaps" alike.
    composable(Screen.Wallet.route) {
        WalletScreen(
            onBack = { navController.popBackStack() },
            onOpenNwc = { navController.navigate(Screen.WalletNwc.route) { launchSingleTop = true } },
        )
    }

    composable(Screen.WalletNwc.route) {
        com.nostrvault.ui.screens.wallet.WalletNwcScreen(
            onBack = { navController.popBackStack() },
            onNoteClick = { noteId ->
                navController.navigate(Screen.NoteDetail.createRoute(noteId))
            },
        )
    }

    composable(Screen.BitcoinWallet.route) {
        BitcoinWalletScreen(
            onBack = { navController.popBackStack() },
            onSweep = { navController.navigate(Screen.BitcoinSweep.route) },
        )
    }

    composable(Screen.BitcoinSweep.route) {
        BitcoinSweepScreen(
            onBack = { navController.popBackStack() },
        )
    }
}
