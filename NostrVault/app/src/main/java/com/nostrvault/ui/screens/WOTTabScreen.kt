package com.nostrvault.ui.screens

import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.ui.platform.LocalContext
import com.nostrvault.ui.components.TrustWebTab
import com.nostrvault.ui.navigation.FloatingNavBarInset
import com.nostrvault.ui.navigation.Screen
import com.nostrvault.ui.navigation.TabReselect
import com.nostrvault.ui.navigation.WebSide
import com.nostrvault.ui.navigation.WebSideStore
import com.nostrvault.ui.navigation.WotDockPicker
import com.nostrvault.ui.navigation.WotOpenRequest
import com.nostrvault.ui.screens.relayriver.RelayRiverScreen
import kotlinx.coroutines.flow.combine

/**
 * The WOT tab, in Media's old slot: the #426 trust globe centred on you with
 * nobody picked. Tapping someone shows how they reach you. Port of iOS
 * WOTTabView (#443). Its other side is your relays as a river ([WebSide]).
 */
@Composable
fun WOTTabScreen(
    onProfileClick: (String) -> Unit,
    onMessage: (String) -> Unit,
    /** Shows the Feed tab, for a relay's feed opened from the river. */
    onOpenFeed: () -> Unit = {},
    /** Where the tab's search opens notes, articles and addresses. */
    searchNav: com.nostrvault.ui.components.WotSearchNav? = null,
) {
    // One flow for the screen's life: a new one each pass would restart its collector.
    val reselects = remember { TabReselect.of(Screen.WOT) }
    val web = WebSideStore.get(LocalContext.current)
    val sides = rememberSaveableStateHolder()
    // "Open in WoT" and a level from the dock's hold menu wait for the globe: show it.
    LaunchedEffect(web) {
        combine(WotOpenRequest.pending, WotDockPicker.request) { person, level -> person != null || level != null }
            .collect { asked -> if (asked) web.show(WebSide.TRUST) }
    }
    val side = web.side
    val flip = web::flip
    sides.SaveableStateProvider(side.id) {
        when (side) {
            WebSide.TRUST -> TrustWebTab(
                onProfileClick = onProfileClick,
                onMessage = onMessage,
                reselects = reselects,
                bottomInset = FloatingNavBarInset.height.value,
                searchNav = searchNav,
                onFlip = flip,
            )
            WebSide.RELAYS -> RelayRiverScreen(reselects = reselects, onFlip = flip, onOpenFeed = onOpenFeed)
        }
    }
}
