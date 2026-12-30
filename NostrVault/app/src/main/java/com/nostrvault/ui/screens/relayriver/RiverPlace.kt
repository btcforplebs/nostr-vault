package com.nostrvault.ui.screens.relayriver

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.CallMade
import androidx.compose.material.icons.filled.Devices
import androidx.compose.material.icons.filled.VerticalAlignBottom
import androidx.compose.material.icons.filled.Water
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.vector.ImageVector
import com.nostrvault.ui.theme.NostrVaultIcons
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/** What was tapped. By key, so it stays right as the map changes. */
internal sealed interface RiverPick {
    data class Source(val id: String) : RiverPick
    data class Outlet(val id: String) : RiverPick
    data class GroupRelay(val id: String) : RiverPick
    data class Device(val id: String) : RiverPick
    /** The closed middle shape: a tap opens it. */
    data object Unit : RiverPick

    /** The relay its card's buttons act on, a group relay too. */
    val relayId: String? get() = (this as? GroupRelay)?.id ?: relay

    /** The relay it is about: lit at both ends when it is at both. */
    val relay: String?
        get() = when (this) {
            is Source -> id
            is Outlet -> id
            else -> null
        }
}

/** The places the menu and a swipe go to. iOS `RiverPlace`. */
internal enum class RiverPlace(val title: String, val menuTitle: String, val icon: ImageVector) {
    ALL("All relays", "All relays", Icons.Filled.Water),
    COMING_IN("Coming in", "Coming in", Icons.Filled.VerticalAlignBottom),
    DEVICES("Your devices", "Your devices", Icons.Filled.Devices),
    GROUPS_LEFT("Group relays", "Group relays, left", NostrVaultIcons.SettingsMediaServers),
    GROUPS_RIGHT("Group relays", "Group relays, right", NostrVaultIcons.SettingsMediaServers),
    GOING_OUT("Going out", "Going out", Icons.AutoMirrored.Filled.CallMade),
    ;

    /** Only places with something in them are offered. */
    fun shows(map: RiverMap): Boolean = when (this) {
        ALL, DEVICES -> true
        COMING_IN -> map.sources.isNotEmpty()
        GOING_OUT -> map.outlets.isNotEmpty()
        GROUPS_LEFT -> map.groupRelays.isNotEmpty()
        GROUPS_RIGHT -> map.groupRelays.size > 1
    }

    fun target(layout: RiverLayout, size: Size): RiverCamera.Look? {
        val core = layout.core
        return when (this) {
            ALL -> RiverCamera.Look(core, 1f)
            // Low enough that the middle's name clears My Relays and the dock.
            COMING_IN -> RiverCamera.Look(Offset(core.x, 306f), 1.75f)
            DEVICES -> {
                val r = RiverLayout.UNIT_OPEN_RADIUS
                RiverCamera.Look(core, RiverCamera.fit(Rect(core, r), size).coerceIn(OPEN_ABOVE + 0.1f, 2.4f))
            }
            GOING_OUT -> RiverCamera.Look(Offset(core.x, 622f), 1.25f)
            GROUPS_LEFT, GROUPS_RIGHT -> {
                val box = layout.groups.filter { (it.center.x < core.x) == (this == GROUPS_LEFT) }
                    .map(::box)
                    .reduceOrNull { a, b -> Rect(min(a.left, b.left), min(a.top, b.top), max(a.right, b.right), max(a.bottom, b.bottom)) }
                    ?: return null
                RiverCamera.Look(box.center, RiverCamera.fit(box, size).coerceIn(1.6f, 4f))
            }
        }
    }

    companion object {
        /** The least zoom the opened middle has room at; further out it closes. */
        const val OPEN_ABOVE = 1.5f

        /** A group relay's circle with room for its name. */
        private fun box(circle: RiverLayout.Circle): Rect {
            val c = circle.center + Offset(0f, 4f)
            return Rect(c.x - circle.radius - 16, c.y - circle.radius - 14, c.x + circle.radius + 16, c.y + circle.radius + 14)
        }

        /** Where the camera is looking, or heading. */
        fun at(camera: RiverCamera, layout: RiverLayout): RiverPlace {
            val (c, z) = camera.heading
            val core = layout.core
            return when {
                z < 1.15f -> ALL
                abs(c.y - core.y) < 100 -> when {
                    abs(c.x - core.x) <= 60 || layout.groups.isEmpty() -> DEVICES
                    c.x < core.x -> GROUPS_LEFT
                    else -> GROUPS_RIGHT
                }
                c.y < core.y -> COMING_IN
                else -> GOING_OUT
            }
        }

        /**
         * A real swipe rides to the next part of the river; a slow drag only
         * moves. [thrown] is where the finger was heading, in dp.
         */
        fun swipe(thrown: Offset, from: RiverPlace, map: RiverMap): RiverPlace? {
            val order = when {
                abs(thrown.y) > 280 && abs(thrown.y) > abs(thrown.x) * 1.4f ->
                    listOf(COMING_IN, DEVICES, GOING_OUT).let { if (thrown.y > 0) it.reversed() else it }
                abs(thrown.x) > 240 && abs(thrown.x) > abs(thrown.y) * 1.4f ->
                    listOf(GROUPS_LEFT, DEVICES, GROUPS_RIGHT).let { if (thrown.x > 0) it.reversed() else it }
                else -> return null
            }
            // From the whole river, or from the side, the middle counts as here.
            val here = order.indexOf(from).takeIf { it >= 0 } ?: 1
            return order.drop(here + 1).firstOrNull { it.shows(map) }
        }
    }
}
