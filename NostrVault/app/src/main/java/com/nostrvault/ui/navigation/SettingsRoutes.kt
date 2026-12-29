package com.nostrvault.ui.navigation

import androidx.navigation.NavGraphBuilder
import androidx.navigation.NavHostController
import androidx.navigation.NavType
import androidx.navigation.compose.composable
import androidx.navigation.navArgument
import com.nostrvault.service.NostrService
import com.nostrvault.ui.screens.settings.AccountSettingsScreen
import com.nostrvault.ui.screens.settings.AdvancedSettingsScreen
import com.nostrvault.ui.screens.settings.AppearanceSettingsScreen
import com.nostrvault.ui.screens.settings.DockSettingsScreen
import com.nostrvault.ui.screens.settings.FeedSettingsScreen
import com.nostrvault.ui.screens.settings.BackupSettingsScreen
import com.nostrvault.ui.screens.settings.BlockedSettingsScreen
import com.nostrvault.ui.screens.settings.MutedWordsScreen
import com.nostrvault.ui.screens.settings.RecentlyDeletedSettingsScreen
import com.nostrvault.ui.screens.settings.BlossomSettingsScreen
import com.nostrvault.service.FollowListCopies
import com.nostrvault.ui.screens.settings.listbackup.ListBackupScreen
import com.nostrvault.ui.screens.settings.ImportSettingsScreen
import com.nostrvault.ui.screens.settings.MediaSettingsScreen
import com.nostrvault.ui.screens.settings.MediaUploadQualityScreen
import com.nostrvault.ui.screens.settings.PrivacySettingsScreen
import com.nostrvault.ui.screens.settings.RelayAccessSettingsScreen
import com.nostrvault.ui.screens.settings.RelaysSimpleScreen
import com.nostrvault.ui.screens.settings.RelayStatusScreen
import androidx.compose.runtime.remember
import com.nostrvault.ui.screens.settings.NotificationSettingsScreen
import com.nostrvault.ui.screens.settings.PowSettingsScreen
import com.nostrvault.ui.screens.settings.RelaysAdvancedScreen
import com.nostrvault.ui.screens.settings.SettingsScreen

/** Settings and its pages, lifted from [NostrVaultNavHost]. */
internal fun NavGraphBuilder.settingsRoutes(
    navController: NavHostController,
    nostrService: NostrService,
) {
    // ── Settings ──────────────────────────────────────────
    composable(Screen.Settings.route) {
        SettingsScreen(
            onNavigate = { screen -> navController.navigate(screen.route) },
            onBack = { navController.popBackStack() },
        )
    }

    composable(Screen.TutorialsSettings.route) {
        com.nostrvault.tutorials.TutorialsSettingsScreen(
            account = nostrService.activeHexPubkey,
            onBack = { navController.popBackStack() },
            // To the tutorial's page, where the replayed card waits.
            onReplay = { id -> navigateToTutorialRoute(navController, tutorialRoute(id)) },
        )
    }

    composable(Screen.AppearanceSettings.route) {
        AppearanceSettingsScreen(
            onBack = { navController.popBackStack() },
        )
    }

    composable(Screen.DockSettings.route) {
        DockSettingsScreen(
            onBack = { navController.popBackStack() },
            onOpen = { screen ->
                navController.openDockScreen(screen)
                navController.popBackStack(screen.route, inclusive = false)
            },
        )
    }

    composable(Screen.FeedSettings.route) {
        FeedSettingsScreen(
            onBack = { navController.popBackStack() },
            onOpenRelays = { navController.navigate(Screen.Relays.route) },
        )
    }

    composable(Screen.AccountSettings.route) {
        AccountSettingsScreen(
            onBack = { navController.popBackStack() },
        )
    }

    composable(Screen.BlockedSettings.route) {
        BlockedSettingsScreen(
            onBack = { navController.popBackStack() },
        )
    }

    composable(Screen.MutedWordsSettings.route) {
        MutedWordsScreen(
            onBack = { navController.popBackStack() },
        )
    }

    composable(Screen.RecentlyDeletedSettings.route) {
        RecentlyDeletedSettingsScreen(
            onBack = { navController.popBackStack() },
        )
    }

    composable(Screen.AdvancedSettings.route) {
        AdvancedSettingsScreen(
            onBack = { navController.popBackStack() },
        )
    }

    composable(Screen.MediaSettings.route) {
        MediaSettingsScreen(
            onBack = { navController.popBackStack() },
            onUploadQuality = { navController.navigate(Screen.MediaUploadQuality.route) },
        )
    }

    composable(Screen.MediaUploadQuality.route) {
        MediaUploadQualityScreen(
            onBack = { navController.popBackStack() },
        )
    }

    composable(Screen.PrivacySettings.route) {
        PrivacySettingsScreen(
            onBack = { navController.popBackStack() },
        )
    }

    composable(Screen.RelayAccessSettings.route) {
        RelayAccessSettingsScreen(
            onBack = { navController.popBackStack() },
        )
    }

    composable(Screen.ImportSettings.route) {
        ImportSettingsScreen(
            onBack = { navController.popBackStack() },
        )
    }

    composable(Screen.BackupSettings.route) {
        BackupSettingsScreen(
            onBack = { navController.popBackStack() },
        )
    }

    composable(Screen.Relays.route) {
        RelaysSimpleScreen(
            onBack = { navController.popBackStack() },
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

    composable(Screen.BlossomSettings.route) {
        BlossomSettingsScreen(
            onBack = { navController.popBackStack() },
            onOpenFipsMesh = { navController.navigate(Screen.Devices.route) },
            onOpenDevice = { npub -> navController.navigate(Screen.Device.createRoute(npub)) },
            onOpenVault = { id -> navController.navigate(Screen.Device.forVault(id)) },
        )
    }

    composable(Screen.PowSettings.route) {
        PowSettingsScreen(
            onBack = { navController.popBackStack() },
        )
    }

    composable(Screen.ListBackup.route) {
        ListBackupScreen(
            onBack = { navController.popBackStack() },
        )
    }

    composable(Screen.FollowListBackup.route) {
        ListBackupScreen(
            onBack = { navController.popBackStack() },
            startAt = FollowListCopies.key,
        )
    }

    composable(Screen.NotificationSettings.route) {
        NotificationSettingsScreen(
            onBack = { navController.popBackStack() },
        )
    }

    composable(Screen.Devices.route) {
        com.nostrvault.ui.screens.devices.DevicesScreen(
            onBack = { navController.popBackStack() },
            onOpenDevice = { npub -> navController.navigate(Screen.Device.createRoute(npub)) },
            onOpenVault = { id -> navController.navigate(Screen.Device.forVault(id)) },
            onAddDevice = { navController.navigate(Screen.PairDevice.route) },
            onOpenMoreOptions = { navController.navigate(Screen.DevicesMoreOptions.route) },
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

    composable(Screen.DevicesMoreOptions.route) {
        com.nostrvault.ui.screens.devices.DevicesMoreOptions(
            onBack = { navController.popBackStack() },
            onPair = { navController.navigate(Screen.PairDevice.route) },
        )
    }

    // The old pages' routes, kept for one release: each opens its new page in its place.
    redirect(navController, Screen.YourDevices.route) { Screen.Devices.route }
    redirect(navController, Screen.MeshSettings.route) { Screen.Devices.route }
    redirect(navController, Screen.DesktopVaults.route) { Screen.Devices.route }
    redirect(navController, Screen.FipsMeshAdvanced.route) { Screen.DevicesMoreOptions.route }
    redirect(navController, Screen.FipsMeshDevice.route) { args -> Screen.Device.createRoute(args?.getString("npub").orEmpty()) }
    redirect(navController, Screen.DesktopVaultDetail.route) { args -> Screen.Device.forVault(args?.getString("id").orEmpty()) }

    composable(Screen.PairDevice.route) {
        com.nostrvault.ui.screens.pairing.PairDeviceScreen(
            onBack = { navController.popBackStack() },
        )
    }
}
