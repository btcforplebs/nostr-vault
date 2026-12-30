package com.nostrvault.ui.navigation

import com.nostrvault.data.model.TrustMap
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The Messages and WoT swipe-up menus' rows and picks (Apple twin DockTabMenusTests.swift, #3024). */
class DockTabMenusTest {
    private val a = MessagesDockMenu.RelayRow("wss://groups.example.com", "Alpha", false)
    private val b = MessagesDockMenu.RelayRow("wss://other.example.com", "Beta", true)

    // ── Messages ──

    @Test fun `Messages sits first, then each relay in the row's order`() {
        val rows = MessagesDockMenu.items(directUnread = false, relays = listOf(b, a), onMessages = false, openRelay = null)
        assertEquals(listOf("messages", "relay:wss://other.example.com", "relay:wss://groups.example.com"), rows.map { it.id })
        assertEquals(listOf("Messages", "Beta", "Alpha"), rows.map { it.title })
        assertEquals("a relay's dot is its own", listOf(false, true, false), rows.map { it.unread })
        assertFalse(rows.any { it.current })
    }

    @Test fun `the check is on what Messages shows, and only while it is on screen`() {
        fun current(on: Boolean, open: String?) = MessagesDockMenu.items(true, listOf(a, b), on, open).map { it.current }
        assertEquals(listOf(true, false, false), current(true, null))
        assertEquals(listOf(false, false, true), current(true, b.url))
        assertEquals(listOf(false, false, false), current(false, b.url))
        assertEquals("a relay you left since", listOf(false, false, false), current(true, "wss://gone.example.com"))
    }

    @Test fun `no relays leaves Messages alone`() {
        assertEquals(listOf("messages"), MessagesDockMenu.items(false, emptyList(), false, null).map { it.id })
    }

    @Test fun `picks resolve back to Messages or the relay`() {
        val urls = listOf(a.url, b.url)
        assertEquals(MessagesDockMenu.Pick.Messages, MessagesDockMenu.pick("messages", urls))
        assertEquals(MessagesDockMenu.Pick.Relay(b.url), MessagesDockMenu.pick("relay:" + b.url, urls))
        assertNull("left since the menu opened", MessagesDockMenu.pick("relay:" + b.url, listOf(a.url)))
        assertNull(MessagesDockMenu.pick("layer:EVERYONE", urls))
    }

    // ── Room (17 groups ran off the top, Logen 2026-12-06; Apple #3194) ──

    private fun many(n: Int, unread: Set<Int> = emptySet()) =
        (0 until n).map { MessagesDockMenu.RelayRow("wss://r$it.example", "R$it", it in unread) }
    private fun capped(n: Int, unread: Set<Int>, maxRows: Int) = MessagesDockMenu.items(false, many(n, unread), false, null, maxRows)

    @Test fun `every relay shows when they fit`() {
        assertEquals(listOf("Messages", "R0", "R1", "R2", "R3", "R4"), capped(5, emptySet(), 6).map { it.title })
    }

    @Test fun `too many relays never pass the cap, the unread ones kept first in order`() {
        assertEquals(listOf("Messages", "R0", "R1", "R2"), capped(17, emptySet(), 4).map { it.title })
        val rows = capped(17, setOf(3, 15, 16), 5)
        assertEquals(listOf("Messages", "R0", "R3", "R15", "R16"), rows.map { it.title })
        assertFalse("nothing unread was left out", rows.first().unread)
    }

    @Test fun `Messages carries the dot of a relay left out`() {
        assertTrue(capped(17, setOf(1, 2, 9), 3).first().unread)
    }

    @Test fun `room rows`() {
        // Pixel-ish phone: tab top ~800 dp below a 24 dp status bar -> 776 dp of room.
        assertEquals(16, DockMenuRoom.rows(776f))
        assertEquals(3, DockMenuRoom.rows(44f * 3 + DockMenuRoom.CHROME_DP - 2f))
        assertEquals(3, DockMenuRoom.rows(0f))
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
        MessagesDockMenu.items(false, listOf(a, b), false, null).forEach { assertTrue(MessagesDockMenu.pick(it.id, listOf(a.url, b.url)) != null) }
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

    // ── Placement under the thumb (#3184's twin) ──

    private val w = 400f
    private val menu = 222f
    private val m = 12f

    @Test fun `menu centres on the finger`() {
        assertEquals(200f - 111f, DockMenuPlacement.left(200f, menu, w, m), 0.001f)
        assertEquals(150f - 111f, DockMenuPlacement.left(150f, menu, w, m), 0.001f)
    }

    @Test fun `a finger near the left edge clamps the menu 12 from it`() {
        assertEquals(12f, DockMenuPlacement.left(40f, menu, w, m), 0.001f)
        assertEquals(12f, DockMenuPlacement.left(0f, menu, w, m), 0.001f)
    }

    @Test fun `a finger near the right edge clamps the menu 12 from it`() {
        assertEquals(400f - 12f - 222f, DockMenuPlacement.left(390f, menu, w, m), 0.001f)
        assertEquals(400f - 12f - 222f, DockMenuPlacement.left(500f, menu, w, m), 0.001f)
    }

    @Test fun `exactly at the clamp edges the finger still centres it`() {
        assertEquals(12f, DockMenuPlacement.left(12f + 111f, menu, w, m), 0.001f)
        assertEquals(166f, DockMenuPlacement.left(400f - 12f - 111f, menu, w, m), 0.001f)
    }

    @Test fun `a menu wider than the screen less margins sits in the middle`() {
        assertEquals((300f - 290f) / 2, DockMenuPlacement.left(10f, 290f, 300f, m), 0.001f)
        assertEquals((300f - 290f) / 2, DockMenuPlacement.left(290f, 290f, 300f, m), 0.001f)
    }

    @Test fun `a custom margin is kept`() {
        assertEquals(24f, DockMenuPlacement.left(0f, menu, w, 24f), 0.001f)
        assertEquals(400f - 24f - 222f, DockMenuPlacement.left(400f, menu, w, 24f), 0.001f)
    }
}
