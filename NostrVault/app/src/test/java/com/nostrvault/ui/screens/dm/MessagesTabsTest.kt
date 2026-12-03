package com.nostrvault.ui.screens.dm

import com.nostrvault.data.model.groups.GroupList10009
import com.nostrvault.data.model.groups.GroupMessage
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.service.DMConversation
import com.nostrvault.service.groups.GroupService
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MessagesTabsTest {
    private val a = GroupRef("wss://groups.example", "a")
    private val b = GroupRef("wss://groups.example", "b")
    private val entries = listOf(GroupList10009.Entry(a, null), GroupList10009.Entry(b, null))

    private fun msg(at: Long, mine: Boolean = false) = GroupMessage("id$at", "p", "hi", at, 9, mine)
    private fun state(vararg m: GroupMessage, loaded: Boolean = true) = GroupService.GroupState(messages = m.toList(), loaded = loaded)

    @Test fun savedTabComesBackAndUnknownFallsBackToDirect() {
        assertEquals(MessagesTab.GROUPS, MessagesTab.fromSaved("GROUPS"))
        assertEquals(MessagesTab.DIRECT, MessagesTab.fromSaved(null))
        assertEquals(MessagesTab.DIRECT, MessagesTab.fromSaved("nonsense"))
    }

    @Test fun directDotFollowsInboxUnread() {
        assertFalse(MessagesTabUnread.direct(listOf(DMConversation("x", emptyList()))))
        assertTrue(MessagesTabUnread.direct(listOf(DMConversation("x", emptyList()), DMConversation("y", emptyList(), unreadCount = 2))))
    }

    @Test fun groupIsUnreadOnlyWhenSomeoneElsePostedAfterTheMark() {
        val states = mapOf(a to state(msg(10), msg(20)), b to state(msg(10), msg(30, mine = true)))
        val unread = MessagesTabUnread.unreadGroups(entries, states, mapOf(a to 15L, b to 10L))
        // a: someone posted at 20 after the mark at 15. b: only my own 30 is newer.
        assertEquals(setOf(a), unread)
    }

    @Test fun groupWithoutMarkIsNeverUnread() {
        val states = mapOf(a to state(msg(10)))
        assertTrue(MessagesTabUnread.unreadGroups(entries, states, emptyMap()).isEmpty())
    }

    @Test fun baselinesOnlyLoadedGroupsWithoutMark() {
        val states = mapOf(a to state(msg(10), msg(40, mine = true)), b to state(msg(5), loaded = false))
        assertEquals(mapOf(a to 40L), MessagesTabUnread.baselines(entries, states, emptyMap()))
        assertTrue(MessagesTabUnread.baselines(entries, states, mapOf(a to 1L)).isEmpty())
    }

    @Test fun loadedEmptyGroupBaselinesAtZeroSoItsFirstMessageLightsTheDot() {
        val marks = MessagesTabUnread.baselines(entries, mapOf(a to state()), emptyMap())
        assertEquals(mapOf(a to 0L), marks)
        assertEquals(setOf(a), MessagesTabUnread.unreadGroups(entries, mapOf(a to state(msg(3))), marks))
    }
}
