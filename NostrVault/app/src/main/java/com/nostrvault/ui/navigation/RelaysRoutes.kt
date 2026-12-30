package com.nostrvault.ui.navigation

import androidx.compose.runtime.remember
import androidx.navigation.NavGraphBuilder
import androidx.navigation.NavHostController
import androidx.navigation.NavType
import androidx.navigation.compose.composable
import androidx.navigation.navArgument
import com.nostrvault.ui.screens.settings.FeedSettingsScreen
import com.nostrvault.ui.screens.settings.RelayStatusScreen
import com.nostrvault.ui.screens.settings.RelaysAdvancedScreen
import com.nostrvault.ui.screens.settings.RelaysSimpleScreen

/**
 * Settings › Relays and every page it opens: in Settings, and in [MyRelaysPanel].
 * [onLeave]: Back on the Relays page itself.
 */
internal fun NavGraphBuilder.relaysRoutes(
    navController: NavHostController,
    onLeave: () -> Unit = { navController.popBackStack() },
) {
    composable(Screen.Relays.route) {
        RelaysSimpleScreen(
            onBack = onLeave,
            onOpenAdvanced = { navController.navigate(Screen.RelaysAdvanced.route) },
            onOpenRelay = { url -> navController.navigate(Screen.RelayStatus.createRoute(url)) },
            onOpenFeedSettings = { navController.navigate(Screen.FeedSettings.route) },
            onOpenVault = { id -> navController.navigate(Screen.Device.forVault(id)) },
        )
    }

    // A relay's page shares the simple screen's draft, so job switches wait for its Save.
    composable(Screen.RelayStatus.route) { entry ->
        val simple = remember(entry) { navController.getBackStackEntry(Screen.Relays.route) }
        RelayStatusScreen(
            url = entry.arguments?.getString("url").orEmpty(),
            onBack = { navController.popBackStack() },
            viewModel = androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel(simple),
        )
    }

    // Advanced shares the Relays page's draft, so its edits wait for that page's Save.
    composable(Screen.RelaysAdvanced.route) {
        val simple = remember(it) { navController.getBackStackEntry(Screen.Relays.route) }
        RelaysAdvancedScreen(
            onBack = { navController.popBackStack() },
            onOpenRelay = { url -> navController.navigate(Screen.RelayStatus.createRoute(url)) },
            viewModel = androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel(simple),
        )
    }

    composable(Screen.FeedSettings.route) {
        FeedSettingsScreen(
            onBack = { navController.popBackStack() },
            onOpenRelays = { navController.navigate(Screen.Relays.route) },
        )
    }

    composable(
        Screen.Device.route,
        arguments = listOf(
            navArgument("npub") { type = NavType.StringType; nullable = true; defaultValue = null },
            navArgument("vault") { type = NavType.StringType; nullable = true; defaultValue = null },
        ),
    ) { entry ->
        com.nostrvault.ui.screens.devices.DeviceScreen(
            npub = entry.arguments?.getString("npub"),
            vaultId = entry.arguments?.getString("vault"),
            onBack = { navController.popBackStack() },
        )
    }
}
