package com.nostrvault.ui.navigation

import com.nostrvault.data.model.TrustMap
import com.nostrvault.data.model.groups.GroupRef

/**
 * The rows of the Messages and WoT tabs' swipe-up menus (Logen 2026-12-03),
 * as plain data so they can be tested. The dock draws them with
 * [DockHoldMenuOverlay]: the first row sits right above the finger, the last
 * one on top. Apple twin: HavenApp/HavenApp/Models/DockTabMenus.swift (#3024).
 */
data class DockMenuItem(
    val id: String,
    val title: String,
    val unread: Boolean = false,
    val current: Boolean = false,
    /** A thin line under this row, as drawn. */
    val dividerBelow: Boolean = false,
)

/**
 * Swipe up on Messages: DM first, then every joined group by name, a red
 * dot on each with something unread. The same lists, names and dots as the
 * Messages screen's top-left menu ([com.nostrvault.ui.screens.dm.MessagesTabPicker]).
 */
object MessagesDockMenu {
    const val DIRECT_ID = "direct"
    const val GROUP_PREFIX = "group:"
    /** The row that opens the Groups list, when not every group fits. */
    const val ALL_GROUPS_ID = "groups"

    data class GroupRow(val ref: GroupRef, val name: String, val unread: Boolean)

    sealed class Pick {
        data object Direct : Pick()
        data class Group(val ref: GroupRef) : Pick()
        /** The Groups list (the menu had no room for every group). */
        data object AllGroups : Pick()
    }

    /**
     * [showingDirect]: Messages is the tab you are on and its Direct list
     * shows. Only DM can be marked current (a group opens over the Groups
     * list, which has no row here).
     *
     * [maxRows] is how many rows fit on screen ([DockMenuRoom]). With more
     * groups than fit (about 17 ran off the top), the unread groups are kept
     * first, then the rest in list order, and the top row is All groups,
     * which opens the Groups list and carries the dot of any group left out.
     * Apple twin: MessagesDockMenu.items(maxRows:) (#3194).
     */
    fun items(
        directUnread: Boolean,
        groups: List<GroupRow>,
        showingDirect: Boolean,
        maxRows: Int = Int.MAX_VALUE,
    ): List<DockMenuItem> {
        val shown = fitting(groups, room = maxRows - 1)
        val rows = mutableListOf(DockMenuItem(DIRECT_ID, "DM", unread = directUnread, current = showingDirect))
        shown.mapTo(rows) { DockMenuItem(GROUP_PREFIX + it.ref.canonicalId, it.name, unread = it.unread) }
        if (shown.size < groups.size) {
            val kept = shown.map { it.ref }.toSet()
            rows += DockMenuItem(ALL_GROUPS_ID, "All groups", unread = groups.any { it.ref !in kept && it.unread })
        }
        return rows
    }

    /**
     * The groups that fit in [room] rows, in list order: all of them when
     * they fit, otherwise one row goes to All groups and the rest are filled
     * unread first.
     */
    fun fitting(groups: List<GroupRow>, room: Int): List<GroupRow> {
        if (groups.size <= room) return groups
        val take = maxOf(0, room - 1)
        val order = groups.indices.filter { groups[it].unread } + groups.indices.filter { !groups[it].unread }
        val kept = order.take(take).toSet()
        return groups.filterIndexed { i, _ -> i in kept }
    }

    /**
     * The Messages screen's top-left menu (Logen 079b2e26, Apple #3012): the
     * same rows as the dock's, then "All groups" under a line, which opens the
     * Groups list and is marked while it shows. A group row is never current.
     * Every group is listed: the drop-down scrolls, so no row cap.
     */
    fun topBarItems(directUnread: Boolean, groups: List<GroupRow>, showingDirect: Boolean, showingGroups: Boolean): List<DockMenuItem> {
        val rows = items(directUnread, groups, showingDirect)
        return rows.dropLast(1) + rows.last().copy(dividerBelow = true) +
            DockMenuItem(ALL_GROUPS_ID, "All groups", current = showingGroups)
    }

    /** The row's id back to what it opens; null for a group that has left the list since the menu opened. */
    fun pick(id: String, groups: List<GroupRef>): Pick? {
        if (id == DIRECT_ID) return Pick.Direct
        if (id == ALL_GROUPS_ID) return Pick.AllGroups
        if (!id.startsWith(GROUP_PREFIX)) return null
        val canonical = id.removePrefix(GROUP_PREFIX)
        return groups.firstOrNull { it.canonicalId == canonical }?.let { Pick.Group(it) }
    }
}

/**
 * Swipe up on WoT: the web's levels as the globe's top-left menu lists them
 * (Everyone, Following, Hop 2 when vouches are in, and each unlocked hop),
 * then Search on top, past a line.
 */
object WotDockMenu {
    const val SEARCH_ID = "search"
    const val LAYER_PREFIX = "layer:"

    sealed class Pick {
        data class Layer(val layer: TrustMap.Layer) : Pick()
        data object Search : Pick()
    }

    /**
     * Hop 2 is offered once the saved web's vouches are read (FeedService.wotVouches,
     * loaded at launch): the globe's own test, so the menu has it before WoT is
     * opened (NV_DOCK_MENUS_BUG_PERF_2026_12_04 bug 3). Null is an old cache without vouches.
     */
    fun hasVouches(saved: Map<String, Int>?): Boolean = saved != null

    /** The levels the globe offers; greyed hops are left out (the globe's own menu says what unlocks them). */
    fun layers(hasVouches: Boolean, unlockedHops: Set<Int>): List<TrustMap.Layer> =
        TrustMap.layers(hasVouches).filter { layer -> layer.hop?.let { it in unlockedHops } ?: true }

    fun items(layers: List<TrustMap.Layer>, current: TrustMap.Layer?): List<DockMenuItem> =
        layers.map { DockMenuItem(LAYER_PREFIX + it.name, it.title, current = it == current) } +
            DockMenuItem(SEARCH_ID, "Search", dividerBelow = true)

    fun pick(id: String): Pick? {
        if (id == SEARCH_ID) return Pick.Search
        if (!id.startsWith(LAYER_PREFIX)) return null
        val name = id.removePrefix(LAYER_PREFIX)
        return TrustMap.Layer.entries.firstOrNull { it.name == name }?.let { Pick.Layer(it) }
    }
}

/**
 * Where the Messages and WoT menus sit across the screen (Logen 2026-12-06):
 * their middle is the finger's x when the menu opens, clamped so the menu
 * keeps [marginPx] from both edges. A menu wider than the screen less the
 * margins sits in the middle. All in the overlay's own px, left = 0.
 * Apple twin: DockMenuPlacement.centerX in HavenApp/HavenApp/Models/DockTabMenus.swift (#3184).
 */
object DockMenuPlacement {
    /** The menu's left edge for a finger at [fingerX], a menu [menuWidth] wide, in a [width]-wide overlay. */
    fun left(fingerX: Float, menuWidth: Float, width: Float, marginPx: Float): Float {
        val lo = marginPx
        val hi = width - marginPx - menuWidth
        if (hi < lo) return (width - menuWidth) / 2
        return (fingerX - menuWidth / 2).coerceIn(lo, hi)
    }
}

/**
 * How many hold-menu rows fit in the room above the tab: rows are 42 dp with
 * 2 dp between them, inside 6 dp of padding, 10 dp clear of the tab and 12 dp
 * clear of the status bar. Never fewer than 3 (DM, one group, All groups).
 * Apple twin: DockMenuRoom in HavenApp/HavenApp/Models/DockTabMenus.swift (#3194).
 */
object DockMenuRoom {
    const val ROW_HEIGHT_DP = 44f
    const val CHROME_DP = 6f * 2 + 10f + 12f

    /** [roomDp]: from the tab's top edge up to the bottom of the status bar. */
    fun rows(roomDp: Float): Int = maxOf(3, ((roomDp - CHROME_DP + 2f) / ROW_HEIGHT_DP).toInt())
}
