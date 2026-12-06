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

    data class GroupRow(val ref: GroupRef, val name: String, val unread: Boolean)

    sealed class Pick {
        data object Direct : Pick()
        data class Group(val ref: GroupRef) : Pick()
    }

    /**
     * [showingDirect]: Messages is the tab you are on and its Direct list
     * shows. Only DM can be marked current (a group opens over the Groups
     * list, which has no row here).
     */
    fun items(directUnread: Boolean, groups: List<GroupRow>, showingDirect: Boolean): List<DockMenuItem> =
        listOf(DockMenuItem(DIRECT_ID, "DM", unread = directUnread, current = showingDirect)) +
            groups.map { DockMenuItem(GROUP_PREFIX + it.ref.canonicalId, it.name, unread = it.unread) }

    /** The row's id back to what it opens; null for a group that has left the list since the menu opened. */
    fun pick(id: String, groups: List<GroupRef>): Pick? {
        if (id == DIRECT_ID) return Pick.Direct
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
