package com.nostrvault.ui.screens.dm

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

    // ── A pick from the Messages tab's menu (NV_DOCK_MENUS_BUG_PERF_2026_12_04 bug 2) ──

    @Test fun `a DM pick lands on Direct with the search and Requests closed`() {
        val landing = DMInboxDockLanding.of(com.nostrvault.ui.navigation.MessagesDockMenu.Pick.Direct)
        assertEquals(MessagesTab.DIRECT, landing.tab)
        assertEquals(null, landing.group)
        assertFalse(landing.searching)
        assertEquals("", landing.query)
        assertFalse(landing.inRequests)
        assertEquals("Back then leaves Messages", DMInboxBack.LEAVE, DMInboxBack.of(landing.searching, landing.inRequests))
    }

    @Test fun `a group pick opens it over an unfiltered Groups list`() {
        val ref = com.nostrvault.data.model.groups.GroupRef("wss://groups.example.com", "alpha")
        val landing = DMInboxDockLanding.of(com.nostrvault.ui.navigation.MessagesDockMenu.Pick.Group(ref))
        assertEquals(MessagesTab.GROUPS, landing.tab)
        assertEquals(ref, landing.group)
        assertFalse("Back to Groups must not reopen the search", landing.searching)
        assertEquals("", landing.query)
        assertFalse(landing.inRequests)
    }

    @Test fun `All groups opens the Groups list with no group on top`() {
        val landing = DMInboxDockLanding.of(com.nostrvault.ui.navigation.MessagesDockMenu.Pick.AllGroups)
        assertEquals(MessagesTab.GROUPS, landing.tab)
        assertEquals(null, landing.group)
        assertFalse(landing.searching)
        assertFalse(landing.inRequests)
    }
}
