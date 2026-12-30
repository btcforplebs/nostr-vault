package com.nostrvault.ui.navigation

import androidx.compose.runtime.*
import androidx.navigation.NavHostController
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.FeedNote
import com.nostrvault.service.FeedService

/** Acts on [PendingDeepLink], lifted from [NostrVaultNavHost]. */
@Composable
internal fun PendingDeepLinkEffect(
    isSetupComplete: Boolean,
    configStore: ConfigStore,
    feedService: FeedService,
    navController: NavHostController,
) {
    // A tap from outside the app — widget, notification, nostr: link — lands in
    // PendingDeepLink; this is the only place that can act on it. Setup has to
    // be finished first: navigating away from the wizard would strand a
    // half-configured install with no way back.
    val pendingLink by PendingDeepLink.target.collectAsState()
    val context = androidx.compose.ui.platform.LocalContext.current
    LaunchedEffect(pendingLink, isSetupComplete) {
        if (pendingLink == null || !isSetupComplete) return@LaunchedEffect
        val target = PendingDeepLink.consume() ?: return@LaunchedEffect
        // Notifications carry the account they arrived for. Switch first, so a
        // mention of a second identity does not open under the first.
        target.accountNpub
            ?.takeIf { it != configStore.config.value.activeOrOwnerNpub() }
            ?.let {
                configStore.switchActiveAccount(it)
                // Same "Switched to <name>" bubble as opening a Vault line.
                configStore.activeAccountHexPubkey.value.takeIf { hex -> hex.isNotEmpty() }
                    ?.let { hex -> com.nostrvault.ui.components.AccountSwitchFlash.show(hex) }
            }
        if (target.mediaPaste) PendingMediaPaste.request()
        // A Live now widget's stream: rebuilt from the copy it drew, so what
        // plays is what was tapped. Gone from the widget's file (the list
        // moved on) leaves just the app open.
        // The player is drawn over the whole app, so a tap that leads anywhere
        // else (a note from a widget, a notification) would land under it.
        if (target.liveAddress == null) com.nostrvault.ui.components.LiveStreamRouter.close()
        target.liveAddress?.let { address ->
            com.nostrvault.widget.WidgetSnapshotStore.read(context).live.streams
                .firstOrNull { it.address == address }
                ?.let { com.nostrvault.widget.LiveNowRules.streamOf(it) }
                ?.let { com.nostrvault.ui.components.LiveStreamRouter.open(it) }
        }
        // An in-app notification tap: the main Vault list at its top, as a
        // Vault triple-tap does, over whatever was open (Logen 01642618).
        if (target.vaultTop) {
            VaultTopRequest.pending = true
            VaultTabPicker.request.value = com.nostrvault.data.model.VaultMode.ACTIVITY
            // Already on the Vault tab: only drop what is stacked on it. A
            // navigate there would rebuild the list from its saved scroll
            // and lose the scroll to the top.
            val onVault = runCatching { navController.getBackStackEntry(Screen.Dashboard.route) }.isSuccess
            if (!onVault) {
                navController.navigate(Screen.Dashboard.route) {
                    popUpTo(Screen.Feed.route) { saveState = true }
                    launchSingleTop = true
                    restoreState = true
                }
            }
            navController.popBackStack(Screen.Dashboard.route, inclusive = false)
            return@LaunchedEffect
        }
        // The Vault tab opens on the half the link names: Media for the
        // gallery and Magic Paste, the relay's lists for a post. A tap naming
        // no list (a widget's Relay) keeps the list the tab had, "Vault" or
        // another.
        if (target.route == Screen.Dashboard.route) {
            val line = target.relayFocus?.takeIf { com.nostrvault.data.model.VaultActivityFocus.opensVaultLine(it.type) }
            when {
                // A post notification: the "Recent" list, on its line (#3215).
                line != null -> VaultSection.showActivity()
                target.vaultMedia || target.relayFocus != null -> VaultSection.show(media = target.vaultMedia)
                else -> VaultSection.leaveMedia()
            }
        }
        // A notification's post goes in the note cache first, so the note
        // screen finds it there and shows it at once instead of fetching.
        target.seedNote?.let {
            feedService.cacheNote(FeedNote.fromEvent(it.id, it.pubkey, it.content, it.tags, it.createdAt, it.kind))
        }
        // The search link opens the globe, whose search it is.
        if (target.route == Screen.WOT.route) WebSideStore.get(context).show(WebSide.TRUST)
        val focus = target.relayFocus
        if (focus == null && (target.route == Screen.Dashboard.route || target.route == Screen.DMInbox.route)) {
            // The inbox a message notification or the dms link names is people, not the relay left open there.
            if (target.route == Screen.DMInbox.route) MessagesDockPicker.request.value = MessagesDockMenu.Pick.Messages
            // A widget's Media or Relay tap, or the dms link: switch to the
            // Vault or Messages tab as the bottom bar does, so its view models
            // and connection are reused rather than a second copy pushed on top.
            navController.navigate(target.route) {
                popUpTo(Screen.Feed.route) { saveState = true }
                launchSingleTop = true
                restoreState = true
            }
            navController.popBackStack(target.route, inclusive = false)
            return@LaunchedEffect
        }
        if (focus == null) {
            // A notification switches tab first, as iOS does: a post opens over
            // the Feed tab, a follower over the Vault's Followers list.
            target.overTab?.let { tab ->
                target.behindFocus?.let {
                    VaultSection.show(media = false)
                    RelayFocus.request(it)
                }
                navController.navigate(tab) {
                    popUpTo(Screen.Feed.route) { saveState = true }
                    launchSingleTop = true
                    restoreState = true
                }
                navController.popBackStack(tab, inclusive = false)
            }
            navController.navigate(target.route) { launchSingleTop = true }
            return@LaunchedEffect
        }
        // A notification about a post: park the target for the Vault tab, then
        // switch to that tab as the bottom bar does — the same instance, so its
        // loaded events are reused — and drop anything stacked on it (an open
        // thread), so the list the tab scrolls is the one on screen.
        // Its line in Vault › Vault first; that list hands it on to the
        // relay half when it has no line for it.
        if (com.nostrvault.data.model.VaultActivityFocus.opensVaultLine(focus.type)) VaultLineFocus.request(focus)
        else RelayFocus.request(focus)
        navController.navigate(Screen.Dashboard.route) {
            popUpTo(Screen.Feed.route) { saveState = true }
            launchSingleTop = true
            restoreState = true
        }
        navController.popBackStack(Screen.Dashboard.route, inclusive = false)
    }
}
