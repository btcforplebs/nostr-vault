package com.nostrvault.ui.navigation

import androidx.navigation.NavGraphBuilder
import androidx.navigation.NavHostController
import androidx.navigation.compose.composable
import com.nostrvault.service.NostrService
import com.nostrvault.ui.screens.settings.AccountSettingsScreen
import com.nostrvault.ui.screens.settings.AdvancedSettingsScreen
import com.nostrvault.ui.screens.settings.AppearanceSettingsScreen
import com.nostrvault.ui.screens.settings.FeedSettingsScreen
import com.nostrvault.ui.screens.settings.BackupSettingsScreen
import com.nostrvault.ui.screens.settings.BlockedSettingsScreen
import com.nostrvault.ui.screens.settings.MutedWordsScreen
import com.nostrvault.ui.screens.settings.RecentlyDeletedSettingsScreen
import com.nostrvault.ui.screens.settings.BlossomSettingsScreen
import com.nostrvault.ui.screens.settings.FollowingBackupScreen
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
import com.nostrvault.ui.screens.settings.desktopvaults.DesktopVaultDetailScreen
import com.nostrvault.ui.screens.settings.desktopvaults.DesktopVaultsScreen
import com.nostrvault.ui.screens.settings.RelayMatrixScreen
import com.nostrvault.ui.screens.settings.fipsmesh.FipsMeshAdvancedScreen
import com.nostrvault.ui.screens.settings.fipsmesh.FipsMeshDeviceScreen
import com.nostrvault.ui.screens.settings.fipsmesh.FipsMeshScreen
import com.nostrvault.ui.screens.settings.SettingsScreen
import com.nostrvault.ui.screens.settings.YourDevicesScreen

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

    // The grid shares the simple screen's draft, so edits carry across both.
    composable(Screen.RelaysAdvanced.route) {
        val simple = remember(it) { navController.getBackStackEntry(Screen.Relays.route) }
        RelayMatrixScreen(
            onBack = { navController.popBackStack() },
            onOpenMediaServers = { navController.navigate(Screen.BlossomSettings.route) },
            onOpenVault = { id -> navController.navigate(Screen.DesktopVaultDetail.createRoute(id)) },
            confirmDiscardOnBack = false,
            viewModel = androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel(simple),
        )
    }

    composable(Screen.BlossomSettings.route) {
        BlossomSettingsScreen(
            onBack = { navController.popBackStack() },
            onOpenFipsMesh = { navController.navigate(Screen.MeshSettings.route) },
            onOpenVault = { id -> navController.navigate(Screen.DesktopVaultDetail.createRoute(id)) },
        )
    }

    composable(Screen.PowSettings.route) {
        PowSettingsScreen(
            onBack = { navController.popBackStack() },
        )
    }

    composable(Screen.FollowingBackup.route) {
        FollowingBackupScreen(
            onBack = { navController.popBackStack() },
        )
    }

    composable(Screen.ListBackup.route) {
        ListBackupScreen(
            onBack = { navController.popBackStack() },
        )
    }

    composable(Screen.CallSettings.route) {
        com.nostrvault.ui.screens.calls.CallSettingsScreen(onBack = { navController.popBackStack() })
    }

    composable(Screen.NotificationSettings.route) {
        NotificationSettingsScreen(
            onBack = { navController.popBackStack() },
        )
    }

    composable(Screen.DesktopVaults.route) {
        DesktopVaultsScreen(
            onBack = { navController.popBackStack() },
            onOpenVault = { id -> navController.navigate(Screen.DesktopVaultDetail.createRoute(id)) },
            onPair = { navController.navigate(Screen.PairDevice.route) },
        )
    }

    composable(Screen.DesktopVaultDetail.route) { entry ->
        DesktopVaultDetailScreen(
            vaultId = entry.arguments?.getString("id").orEmpty(),
            onBack = { navController.popBackStack() },
            onPair = { navController.navigate(Screen.PairDevice.route) },
        )
    }

    composable(Screen.YourDevices.route) {
        YourDevicesScreen(
            onBack = { navController.popBackStack() },
            onOpenDevice = { npub -> navController.navigate(Screen.FipsMeshDevice.createRoute(npub)) },
            onLinkDevice = { navController.navigate(Screen.PairDevice.route) },
            onOpenMesh = { navController.navigate(Screen.MeshSettings.route) },
            onOpenDesktopByAddress = { navController.navigate(Screen.DesktopVaults.route) },
        )
    }

    composable(Screen.MeshSettings.route) {
        FipsMeshScreen(
            onBack = { navController.popBackStack() },
            onOpenDevice = { npub -> navController.navigate(Screen.FipsMeshDevice.createRoute(npub)) },
            onOpenAdvanced = { navController.navigate(Screen.FipsMeshAdvanced.route) },
            onLinkDevice = { navController.navigate(Screen.PairDevice.route) },
        )
    }

    composable(Screen.FipsMeshDevice.route) { entry ->
        FipsMeshDeviceScreen(
            npub = entry.arguments?.getString("npub").orEmpty(),
            onBack = { navController.popBackStack() },
        )
    }

    composable(Screen.FipsMeshAdvanced.route) {
        FipsMeshAdvancedScreen(
            onBack = { navController.popBackStack() },
        )
    }

    composable(Screen.PairDevice.route) {
        com.nostrvault.ui.screens.pairing.PairDeviceScreen(
            onBack = { navController.popBackStack() },
        )
    }
}
