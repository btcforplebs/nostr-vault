package com.nostrvault.data.model.groups

import com.nostrvault.data.model.FeedMenuSettings
import com.nostrvault.data.model.FeedMode
import com.nostrvault.data.model.groups.GroupsFeedTab.LIVE
import com.nostrvault.data.model.groups.GroupsFeedTab.MEDIA
import com.nostrvault.data.model.groups.GroupsFeedTab.NOTES
import com.nostrvault.data.model.groups.GroupsFeedTab.VOICE
import com.nostrvault.ui.screens.feed.groups.GroupsFeedBarFit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Which relay and feed the Groups feed opens on, and which buttons a relay gets. */
class GroupsFeedPlacesTest {
    private val a = "wss://a.example.com"
    private val b = "wss://b.example.com"

    @Test
    fun `it reopens on the last relay, and on the last feed there`() {
        val places = GroupsFeedPlaces().opening(a, null, 1).found(notes = true, media = true, complete = false, url = a)
            .opening(a, GroupsFeedSpot(MEDIA), 2).opening(b, null, 3).opening(a, null, 4)
        assertEquals(a, places.current(listOf(b, a)))
        assertEquals(GroupsFeedSpot(MEDIA), places.spot(a, places.tabs(a, streams = false)))
        assertEquals(GroupsFeedSpot(NOTES), places.spot(b, places.tabs(b, streams = false)))
    }

    @Test
    fun `a relay you left gives way to the first one, and none is none`() {
        val places = GroupsFeedPlaces().opening(a, null, 1)
        assertEquals("the list isn't in yet", a, places.current(null))
        assertEquals(b, places.current(listOf(b)))
        assertNull(places.current(emptyList()))
    }

    @Test
    fun `only what the relay has gets a button`() {
        val fresh = GroupsFeedPlaces().opening(a, null, 1)
        assertEquals(listOf(NOTES), fresh.tabs(a, streams = false))
        val all = fresh.found(notes = true, media = true, complete = false, url = a).voice(true, a)
        assertEquals(listOf(NOTES, MEDIA, LIVE, VOICE), all.tabs(a, streams = true))
        assertEquals(listOf(NOTES, MEDIA), all.voice(false, a).tabs(a, streams = false))
        val voiceOnly = fresh.found(notes = false, media = false, complete = true, url = a).voice(true, a)
        assertEquals(listOf(VOICE), voiceOnly.tabs(a, streams = false))
        assertEquals("nothing at all keeps Notes, to say so", listOf(NOTES), voiceOnly.voice(false, a).tabs(a, streams = false))
    }

    @Test
    fun `a feed the relay no longer has opens on what it does have`() {
        val places = GroupsFeedPlaces().opening(a, GroupsFeedSpot(LIVE), 1)
        assertEquals(GroupsFeedSpot(NOTES), places.spot(a, places.tabs(a, streams = false)))
    }

    @Test
    fun `your relays, the newest message first, each once`() {
        val groups = listOf(GroupRef(a, "one") to 5L, GroupRef(b, "two") to 9L, GroupRef(a, "three") to 7L)
        assertEquals(listOf(b, a), GroupsFeedPage.relays(groups))
    }

    @Test
    fun `the first group stars Groups while there is room`() {
        assertTrue(FeedMode.GROUPS in FeedMenuSettings.withGroups(setOf(FeedMode.FOLLOWING))!!)
        assertNull(FeedMenuSettings.withGroups(setOf(FeedMode.FOLLOWING, FeedMode.GROUPS)))
        assertNull(FeedMenuSettings.withGroups(FeedMode.entries.filter { it != FeedMode.GROUPS }.take(FeedMenuSettings.MAX_STARRED).toSet()))
    }

    @Test
    fun `a narrow bar or large text drops the word Chats`() {
        assertTrue(GroupsFeedBarFit.showsChatsWord(250f, 1f))
        assertFalse(GroupsFeedBarFit.showsChatsWord(200f, 1f))
        assertFalse(GroupsFeedBarFit.showsChatsWord(250f, 1.5f))
    }
}
