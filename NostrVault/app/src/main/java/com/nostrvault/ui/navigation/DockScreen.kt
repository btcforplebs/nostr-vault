package com.nostrvault.ui.navigation

import androidx.compose.ui.graphics.vector.ImageVector
import com.nostrvault.ui.theme.NostrVaultIcons

/**
 * The dock, left to right: the same five for everyone (Logen 2026-12-29).
 * Links, notifications, back and the hold menus go by [screen]'s route, never
 * by place in the dock. iOS `DockScreen`.
 */
enum class DockScreen(val screen: Screen, val label: String, val icon: ImageVector) {
    FEED(Screen.Feed, "Feed", NostrVaultIcons.TabFeed),
    // Messages in Search's old slot (Logen 2026-12-02): the DM inbox and Requests.
    // Searching everyone is the WoT page's search; your own stuff, the Vault's.
    MESSAGES(Screen.DMInbox, "Messages", NostrVaultIcons.Messages),
    PROFILE(Screen.Profile, "Profile", NostrVaultIcons.Profile),
    // WOT before Vault, as on iOS (#446).
    // Its name and icon follow the side it shows ([WebSide]).
    WOT(Screen.WOT, "WoT", NostrVaultIcons.TabWoT),
    // Media and Relay in one (iOS #443); the route keeps the Relay tab's name,
    // so notification routing still lands here.
    VAULT(Screen.Dashboard, "Vault", NostrVaultIcons.TabVault),
    ;

    /** The Profile tab has its own route: [Screen.Profile] is a pushed profile. */
    val route: String get() = if (this == PROFILE) PROFILE_TAB_ROUTE else screen.route
}
