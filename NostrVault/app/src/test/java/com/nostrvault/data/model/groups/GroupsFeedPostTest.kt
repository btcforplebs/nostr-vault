package com.nostrvault.data.model.groups

import org.junit.Assert.assertEquals
import org.junit.Test

/** Post in the Groups feed goes to the relay on screen or nowhere, never to the usual relays. */
class GroupsFeedPostTest {
    private val a = "wss://a.example.com"
    private val open = GroupsFeedPage(relay = GroupsFeedPage.Relay(a, "a", null), isKnown = true)

    @Test
    fun `with a relay open, to that relay alone`() =
        assertEquals(GroupsFeedPost.Only(a), GroupsFeedPost.from(open) { false })

    @Test
    fun `on Never Connect, nowhere, whether or not your list is in`() {
        assertEquals(GroupsFeedPost.Nowhere, GroupsFeedPost.from(open) { it == a })
        assertEquals(GroupsFeedPost.Nowhere, GroupsFeedPost.from(open.copy(isKnown = false)) { it == a })
    }

    @Test
    fun `no relay is a post as usual only once your groups are known`() {
        assertEquals(GroupsFeedPost.Nowhere, GroupsFeedPost.from(GroupsFeedPage()) { false })
        assertEquals(GroupsFeedPost.AsUsual, GroupsFeedPost.from(GroupsFeedPage(isKnown = true)) { false })
    }
}
