package com.nostrvault.ui.navigation

import com.nostrvault.data.model.TrustMap
import com.nostrvault.data.model.groups.GroupRef
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The Messages and WoT swipe-up menus' rows and picks (Apple twin DockTabMenusTests.swift, #3024). */
class DockTabMenusTest {
    private val a = GroupRef("wss://groups.example.com", "alpha")
    private val b = GroupRef("wss://other.example.com", "beta")

    // ── Messages ──

    @Test fun `DM sits first, then each group in list order`() {
        val rows = MessagesDockMenu.items(
            directUnread = false,
            groups = listOf(MessagesDockMenu.GroupRow(a, "Alpha", false), MessagesDockMenu.GroupRow(b, "Beta", true)),
            showingDirect = false,
        )
        assertEquals(listOf("direct", "group:groups.example.com'alpha", "group:other.example.com'beta"), rows.map { it.id })
        assertEquals(listOf("DM", "Alpha", "Beta"), rows.map { it.title })
    }

    @Test fun `unread dots follow DM and each group`() {
        val rows = MessagesDockMenu.items(
            directUnread = true,
            groups = listOf(MessagesDockMenu.GroupRow(a, "Alpha", false), MessagesDockMenu.GroupRow(b, "Beta", true)),
            showingDirect = false,
        )
        assertEquals(listOf(true, false, true), rows.map { it.unread })
    }

    @Test fun `only DM is marked current, and only while Direct shows`() {
        val groups = listOf(MessagesDockMenu.GroupRow(a, "Alpha", false))
        assertEquals(listOf(true, false), MessagesDockMenu.items(false, groups, showingDirect = true).map { it.current })
        assertEquals(listOf(false, false), MessagesDockMenu.items(false, groups, showingDirect = false).map { it.current })
    }

    @Test fun `no groups leaves DM alone`() {
        assertEquals(listOf("direct"), MessagesDockMenu.items(false, emptyList(), false).map { it.id })
    }

    @Test fun `messages picks resolve back to DM or the group`() {
        val joined = listOf(a, b)
        assertEquals(MessagesDockMenu.Pick.Direct, MessagesDockMenu.pick("direct", joined))
        assertEquals(MessagesDockMenu.Pick.Group(b), MessagesDockMenu.pick("group:other.example.com'beta", joined))
    }

    @Test fun `a group left since the menu opened picks nothing`() {
        assertNull(MessagesDockMenu.pick("group:other.example.com'beta", listOf(a)))
        assertNull(MessagesDockMenu.pick("layer:EVERYONE", listOf(a)))
    }

    // ── WoT ──

    @Test fun `levels follow the globe's menu, locked hops left out`() {
        assertEquals(
            listOf(TrustMap.Layer.EVERYONE, TrustMap.Layer.FOLLOWING),
            WotDockMenu.layers(hasVouches = false, unlockedHops = emptySet()),
        )
        assertEquals(
            listOf(TrustMap.Layer.EVERYONE, TrustMap.Layer.FOLLOWING, TrustMap.Layer.CLOSE, TrustMap.Layer.HOP3),
            WotDockMenu.layers(hasVouches = true, unlockedHops = setOf(3)),
        )
        assertEquals(TrustMap.layers(true), WotDockMenu.layers(true, setOf(3, 4, 5)))
    }

    @Test fun `Search sits on top past a line`() {
        val rows = WotDockMenu.items(listOf(TrustMap.Layer.EVERYONE, TrustMap.Layer.FOLLOWING), current = null)
        assertEquals(listOf("layer:EVERYONE", "layer:FOLLOWING", "search"), rows.map { it.id })
        assertEquals(listOf("Everyone", "Following", "Search"), rows.map { it.title })
        assertTrue(rows.last().dividerBelow)
        assertFalse(rows.dropLast(1).any { it.dividerBelow })
    }

    @Test fun `the level on the globe is current only while WoT shows`() {
        val layers = listOf(TrustMap.Layer.EVERYONE, TrustMap.Layer.FOLLOWING)
        assertEquals(listOf(false, true, false), WotDockMenu.items(layers, TrustMap.Layer.FOLLOWING).map { it.current })
        assertEquals(listOf(false, false, false), WotDockMenu.items(layers, null).map { it.current })
    }

    @Test fun `wot picks resolve back to a level or Search`() {
        assertEquals(WotDockMenu.Pick.Search, WotDockMenu.pick("search"))
        assertEquals(WotDockMenu.Pick.Layer(TrustMap.Layer.HOP4), WotDockMenu.pick("layer:HOP4"))
        assertNull(WotDockMenu.pick("layer:NOPE"))
        assertNull(WotDockMenu.pick("direct"))
    }

    @Test fun `every row id round-trips`() {
        val layers = TrustMap.layers(true)
        WotDockMenu.items(layers, null).forEach { assertTrue(WotDockMenu.pick(it.id) != null) }
        val groups = listOf(MessagesDockMenu.GroupRow(a, "A", false), MessagesDockMenu.GroupRow(b, "B", false))
        MessagesDockMenu.items(false, groups, false).forEach { assertTrue(MessagesDockMenu.pick(it.id, listOf(a, b)) != null) }
    }

    // ── WoT Hop 2 at launch (NV_DOCK_MENUS_BUG_PERF_2026_12_04 bug 3) ──

    @Test fun `saved vouches offer Hop 2 before the globe has been opened`() {
        val layers = WotDockMenu.layers(WotDockMenu.hasVouches(mapOf("aa" to 3)), emptySet())
        assertTrue(TrustMap.Layer.CLOSE in layers)
    }

    @Test fun `a saved web with no one past your follows still offers Hop 2, as the globe does`() {
        assertTrue(WotDockMenu.hasVouches(emptyMap()))
    }

    @Test fun `an old cache without vouches leaves Hop 2 out`() {
        assertFalse(WotDockMenu.hasVouches(null))
        assertFalse(TrustMap.Layer.CLOSE in WotDockMenu.layers(WotDockMenu.hasVouches(null), emptySet()))
    }

    @Test fun `the menu no longer waits on the globe to report vouches`() {
        val fields = WotDockPicker::class.java.declaredFields.map { it.name }
        assertFalse("hasVouches came from the globe only", fields.any { it.startsWith("hasVouches") })
    }
}
