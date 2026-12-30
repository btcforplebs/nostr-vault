package com.nostrvault.ui.screens.dm

import com.nostrvault.ui.navigation.MessagesDockMenu
import com.nostrvault.ui.navigation.MessagesDockPicker
import com.nostrvault.ui.navigation.RelayChatsVisit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** NV_MESSAGES_UX_CHECK 2026-11-18, B7 and B10 on Android. */
class DMInboxNavigationTest {
    @Test fun `Back closes search first, then Requests, then leaves`() {
        assertEquals(DMInboxBack.CLOSE_SEARCH, DMInboxBack.of(searching = true, inRequests = true))
        assertEquals(DMInboxBack.CLOSE_SEARCH, DMInboxBack.of(searching = true, inRequests = false))
        assertEquals(DMInboxBack.CLOSE_REQUESTS, DMInboxBack.of(searching = false, inRequests = true))
        assertEquals(DMInboxBack.LEAVE, DMInboxBack.of(searching = false, inRequests = false))
    }

    @Test fun `an inbox with only requests says so instead of going blank`() {
        assertTrue(dmInboxOnlyRequests(inboxEmpty = true, requestCount = 2, inRequests = false, searching = false))
        assertFalse("inside Requests the list shows them", dmInboxOnlyRequests(true, 2, inRequests = true, searching = false))
        assertFalse("a search has its own empty line", dmInboxOnlyRequests(true, 2, inRequests = false, searching = true))
        assertFalse("no requests: the usual empty state", dmInboxOnlyRequests(true, 0, inRequests = false, searching = false))
        assertFalse(dmInboxOnlyRequests(inboxEmpty = false, requestCount = 2, inRequests = false, searching = false))
    }

    @Test fun `the requests line counts`() {
        assertEquals("1 message request is waiting", dmRequestsLine(1))
        assertEquals("3 message requests are waiting", dmRequestsLine(3))
    }

    @Test fun `Back leaves a relay's chats for Messages`() {
        assertEquals(DMInboxBack.CLOSE_RELAY, DMInboxBack.of(searching = false, inRequests = false, inRelay = true))
        assertEquals(DMInboxBack.CLOSE_SEARCH, DMInboxBack.of(searching = true, inRequests = false, inRelay = true))
    }

    // ── A pick from the Messages tab's menu (NV_DOCK_MENUS_BUG_PERF_2026_12_04 bug 2) ──

    @Test fun `Messages and a relay both land with the search and Requests closed`() {
        val relay = "wss://groups.example.com"
        val picks = mapOf(MessagesDockMenu.Pick.Messages to null, MessagesDockMenu.Pick.Relay(relay) to relay)
        for ((pick, opens) in picks) {
            val landing = DMInboxDockLanding.of(pick)
            assertEquals(opens, landing.relay)
            assertFalse("Back must not reopen the search", landing.searching)
            assertEquals("", landing.query)
            assertFalse(landing.inRequests)
        }
    }

    @Test fun `a visit from Feed asks for its relay and the Messages tab`() {
        RelayChatsVisit.open("wss://groups.example.com")
        assertTrue(RelayChatsVisit.waiting.value)
        assertEquals(MessagesDockMenu.Pick.Relay("wss://groups.example.com"), MessagesDockPicker.take())
        RelayChatsVisit.waiting.value = false
    }
}
