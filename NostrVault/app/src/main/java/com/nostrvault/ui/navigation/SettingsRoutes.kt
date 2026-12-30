package com.nostrvault.ui.navigation

import androidx.navigation.NavGraphBuilder
import androidx.navigation.NavHostController
import androidx.navigation.compose.composable
import com.nostrvault.service.NostrService
import com.nostrvault.ui.screens.settings.AccountSettingsScreen
import com.nostrvault.ui.screens.settings.AdvancedSettingsScreen
import com.nostrvault.ui.screens.settings.AppearanceSettingsScreen
import com.nostrvault.ui.screens.settings.DockSettingsScreen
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
import com.nostrvault.ui.screens.settings.NotificationSettingsScreen
import com.nostrvault.ui.screens.settings.PowSettingsScreen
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

    relaysRoutes(navController)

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
