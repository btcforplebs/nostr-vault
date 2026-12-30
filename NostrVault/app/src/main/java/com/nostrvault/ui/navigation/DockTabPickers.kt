package com.nostrvault.ui.navigation

import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.statusBars
import androidx.compose.runtime.Composable
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.dp
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import com.nostrvault.data.model.TrustMap
import com.nostrvault.service.FeedService
import com.nostrvault.service.TrustMapOuterWatch
import com.nostrvault.service.groups.GroupService
import com.nostrvault.ui.components.icon
import com.nostrvault.ui.theme.NostrVaultIcons
import dagger.hilt.EntryPoint
import dagger.hilt.InstallIn
import dagger.hilt.android.EntryPointAccessors
import dagger.hilt.components.SingletonComponent
import kotlinx.coroutines.flow.MutableStateFlow

@EntryPoint
@InstallIn(SingletonComponent::class)
interface DockTabPickersEntryPoint {
    fun groupService(): GroupService
    fun groupRelays(): com.nostrvault.service.groups.GroupRelays
    fun trustMapOuterWatch(): TrustMapOuterWatch
    fun feedService(): FeedService
}

/**
 * Hold (or swipe up on) the Messages tab, slide onto Messages or one of your
 * group relays, let go: it opens. Rows from [MessagesDockMenu]; the gesture and the menu are
 * the shared dock engine ([DockHoldMenu]). iOS: MessagesTabHoldItem.swift (#3024).
 */
@Stable
object MessagesDockPicker {
    val menu = DockHoldMenu<String>()

    /**
     * A pick waiting for the Messages list to apply it: the list may not be
     * built yet (first visit), so the pick is parked here until it takes it.
     */
    val request = MutableStateFlow<MessagesDockMenu.Pick?>(null)

    /** The relay whose chats Messages shows, reported by it; drives the checkmark. */
    var openRelay by mutableStateOf<String?>(null)

    /** Each listed row's name, for the tab's accessibility actions. */
    internal var titles: Map<String, String> = emptyMap()

    fun take(): MessagesDockMenu.Pick? = request.value.also { request.value = null }

    /** A row's id to what it opens, against the relays of the groups joined now; parks it in [request]. */
    fun open(context: android.content.Context, id: String): Boolean {
        val relays = EntryPointAccessors.fromApplication(context.applicationContext, DockTabPickersEntryPoint::class.java)
            .groupService().entries.value.map { it.ref.relayUrl }
        request.value = MessagesDockMenu.pick(id, relays) ?: return false
        return true
    }
}

/**
 * Hold (or swipe up on) the WoT tab, slide onto a level of your web or
 * Search, let go: the globe shows it. Rows from [WotDockMenu].
 * iOS: WOTTabHoldItem.swift + WOTDockRoute.swift (#3024).
 */
@Stable
object WotDockPicker {
    val menu = DockHoldMenu<String>()

    /** What the WoT tab's globe shows, reported by it; drives the checkmark. */
    var shownLayer by mutableStateOf(TrustMap.Layer.EVERYONE)

    /** A pick waiting for the WoT tab's globe (it may not be built yet). */
    val request = MutableStateFlow<WotDockMenu.Pick?>(null)

    fun take(): WotDockMenu.Pick? = request.value.also { request.value = null }

    /** A row's id to what it opens; parks it in [request]. */
    fun open(id: String): Boolean {
        request.value = WotDockMenu.pick(id) ?: return false
        return true
    }
}

/**
 * The rows, read when the menu opens rather than watched: watching the
 * groups would redraw this on every message. Kept through the close
 * animation.
 */
@Composable
private fun rowsWhileOpen(menu: DockHoldMenu<String>, read: () -> List<DockMenuItem>): List<DockMenuItem> {
    val open = menu.isOpen
    val last = remember { arrayOf(emptyList<DockMenuItem>()) }
    return remember(open) { if (open) read().also { last[0] = it } else last[0] }
}

@Composable
private fun DockTabMenuOverlay(
    menu: DockHoldMenu<String>,
    rows: List<DockMenuItem>,
    icon: (String) -> ImageVector,
    closeLabel: String,
    onPick: (String) -> Unit,
    modifier: Modifier,
    /** A relay's own picture, drawn in the icon's place. */
    picture: (String) -> (@Composable () -> Unit)? = { null },
) {
    val byId = rows.associateBy { it.id }
    DockHoldMenuOverlay(
        menu = menu,
        items = rows.map { it.id },
        row = { id ->
            val r = byId.getValue(id)
            DockHoldRow(icon(id), r.title, current = r.current, hasNews = r.unread, dividerBelow = r.dividerBelow, picture = picture(id))
        },
        closeLabel = closeLabel,
        onPick = onPick,
        modifier = modifier,
    )
}

/** The Messages menu, over the whole window above the bar. */
@Composable
fun MessagesDockPickerOverlay(
    directUnread: Boolean,
    /** Messages is the tab on screen: what it shows carries the checkmark. */
    onMessagesTab: Boolean,
    /** A row's id; the same as a pick by the tab's own gesture. */
    onPick: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val entry = remember(context) {
        EntryPointAccessors.fromApplication(context.applicationContext, DockTabPickersEntryPoint::class.java)
    }
    val relays = remember(entry) { entry.groupRelays() }
    val pictures = remember { mutableMapOf<String, String?>() }
    val density = LocalDensity.current
    val statusTopPx = WindowInsets.statusBars.getTop(density)
    val rows = rowsWhileOpen(MessagesDockPicker.menu) {
        // Already sorted (GroupRelays): nothing is worked out while the menu opens.
        val mine = relays.relays.value
        pictures.clear()
        mine.forEach { pictures[MessagesDockMenu.RELAY_PREFIX + it.url] = it.iconUrl }
        MessagesDockMenu.items(
            directUnread = directUnread,
            relays = mine.map { MessagesDockMenu.RelayRow(it.url, com.nostrvault.util.CleanMode.shown(it.name), unread = it.newCount > 0) },
            onMessages = onMessagesTab,
            openRelay = MessagesDockPicker.openRelay,
            // The menu grows up from the tab: the rows that fit below the status bar (#3194's twin).
            maxRows = DockMenuRoom.rows((MessagesDockPicker.menu.anchor.top - statusTopPx) / density.density),
        )
    }
    androidx.compose.runtime.SideEffect { MessagesDockPicker.titles = rows.associate { it.id to it.title } }
    DockTabMenuOverlay(
        menu = MessagesDockPicker.menu,
        rows = rows,
        icon = { id -> if (id == MessagesDockMenu.MESSAGES_ID) NostrVaultIcons.Messages else NostrVaultIcons.SettingsMediaServers },
        closeLabel = "Close Messages lists",
        onPick = onPick,
        modifier = modifier,
        picture = { id ->
            if (id == MessagesDockMenu.MESSAGES_ID) null
            else ({ com.nostrvault.ui.screens.groups.GroupPicture(pictures[id], 24.dp, NostrVaultIcons.SettingsMediaServers) })
        },
    )
}

/** The WoT menu, over the whole window above the bar. */
@Composable
fun WotDockPickerOverlay(
    /** WoT is the tab on screen: its level carries the checkmark. */
    onWotTab: Boolean,
    /** A row's id; the same as a pick by the tab's own gesture. */
    onPick: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val services = remember(context) {
        EntryPointAccessors.fromApplication(context.applicationContext, DockTabPickersEntryPoint::class.java)
    }
    val watch = remember(services) { services.trustMapOuterWatch() }
    val feed = remember(services) { services.feedService() }
    val rows = rowsWhileOpen(WotDockPicker.menu) {
        val outer = watch.outer.value
        val unlocked = TrustMap.Layer.entries.mapNotNull { it.hop }.filter(outer::unlocks).toSet()
        WotDockMenu.items(
            // The saved web's vouches, read at launch: Hop 2 without the globe opened first.
            layers = WotDockMenu.layers(WotDockMenu.hasVouches(feed.wotVouches.value), unlocked),
            current = if (onWotTab) WotDockPicker.shownLayer else null,
        )
    }
    DockTabMenuOverlay(
        menu = WotDockPicker.menu,
        rows = rows,
        icon = { id -> (WotDockMenu.pick(id) as? WotDockMenu.Pick.Layer)?.layer?.icon ?: NostrVaultIcons.Search },
        closeLabel = "Close WoT levels",
        onPick = onPick,
        modifier = modifier,
    )
}

/** The Messages list takes a pick from its tab's menu: on arrival, or at once while it shows. */
@Composable
fun MessagesDockRequestEffect(apply: (MessagesDockMenu.Pick) -> Unit) {
    val current = androidx.compose.runtime.rememberUpdatedState(apply)
    androidx.compose.runtime.LaunchedEffect(Unit) {
        MessagesDockPicker.request.collect { if (it != null) MessagesDockPicker.take()?.let(current.value) }
    }
}

/** The WoT tab's globe takes a pick from its tab's menu, and says what it shows. */
@Composable
fun WotDockRequestEffect(layer: TrustMap.Layer, apply: (WotDockMenu.Pick) -> Unit) {
    androidx.compose.runtime.SideEffect { WotDockPicker.shownLayer = layer }
    val current = androidx.compose.runtime.rememberUpdatedState(apply)
    androidx.compose.runtime.LaunchedEffect(Unit) {
        WotDockPicker.request.collect { if (it != null) WotDockPicker.take()?.let(current.value) }
    }
}
