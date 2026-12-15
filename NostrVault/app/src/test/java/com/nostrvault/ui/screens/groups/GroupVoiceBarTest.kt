package com.nostrvault.ui.screens.groups

import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.service.groups.GroupVoiceService.Person
import com.nostrvault.service.groups.GroupVoiceService.State
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The app-wide voice controls while a room keeps going in the background:
 * the folded disc mutes a member, opens the room for a listener or a join
 * still connecting, and is gone when not in a room. Apple twin:
 * GroupVoiceSessionTests (#3288).
 */
class GroupVoiceBarTest {
    private val ref = GroupRef("wss://pyramid.example", "g")
    private val me = Person("me", null, isMe = true, speaking = false, micOn = true)
    private val them = Person("them", null, isMe = false, speaking = true, micOn = true)

    private fun room(canPublish: Boolean = true, muted: Boolean = false, people: List<Person> = listOf(me)) =
        State.InRoom(ref, canPublish = canPublish, muted = muted, people = people)

    @Test fun notInARoomShowsNothing() {
        for (s in listOf(State.Idle, State.Failed(ref, "no"))) {
            assertFalse(GroupVoiceBar.isActive(s))
            assertNull(GroupVoiceBar.collapsedTap(s))
            assertEquals("", GroupVoiceBar.collapsedLabel(s))
        }
    }

    @Test fun memberTapMutesAndUnmutes() {
        assertEquals(GroupVoiceBar.Tap.ToggleMute, GroupVoiceBar.collapsedTap(room()))
        assertEquals("Mute", GroupVoiceBar.collapsedLabel(room(muted = false)))
        assertEquals("Unmute", GroupVoiceBar.collapsedLabel(room(muted = true)))
        assertEquals(GroupVoiceBar.Mic.On, GroupVoiceBar.mic(room(muted = false)))
        assertEquals(GroupVoiceBar.Mic.Off, GroupVoiceBar.mic(room(muted = true)))
    }

    @Test fun listenerAndJoiningOpenTheRoom() {
        val listening = room(canPublish = false, muted = true)
        assertEquals(GroupVoiceBar.Tap.OpenRoom, GroupVoiceBar.collapsedTap(listening))
        assertEquals(GroupVoiceBar.Mic.Listening, GroupVoiceBar.mic(listening))
        assertEquals(GroupVoiceBar.Tap.OpenRoom, GroupVoiceBar.collapsedTap(State.Joining(ref)))
        assertEquals("Open the voice room", GroupVoiceBar.collapsedLabel(State.Joining(ref)))
        assertTrue(GroupVoiceBar.isActive(State.Joining(ref)))
    }

    @Test fun holdToReactOnlyForAMemberInTheRoom() {
        assertTrue(GroupVoiceBar.canReact(room()))
        assertTrue("muted can still react", GroupVoiceBar.canReact(room(muted = true)))
        assertFalse("listen-only pass", GroupVoiceBar.canReact(room(canPublish = false)))
        assertFalse(GroupVoiceBar.canReact(State.Joining(ref)))
        assertFalse(GroupVoiceBar.canReact(State.Idle))
    }

    @Test fun statusLine() {
        assertEquals("Joining voice room…", GroupVoiceBar.status(State.Joining(ref)))
        assertEquals("Listening", GroupVoiceBar.status(room(canPublish = false)))
        assertEquals("Mic on · 2 in the room", GroupVoiceBar.status(room(people = listOf(me, them))))
        assertEquals("Muted · 1 in the room", GroupVoiceBar.status(room(muted = true)))
        assertEquals("Mic on · 1 in the room", GroupVoiceBar.status(room(people = emptyList())))
        assertEquals("Reconnecting…", GroupVoiceBar.status(room().copy(reconnecting = true)))
    }

    @Test fun ringBrightensWhileSomeoneTalks() {
        assertFalse(GroupVoiceBar.anyoneSpeaking(room()))
        assertTrue(GroupVoiceBar.anyoneSpeaking(room(people = listOf(me, them))))
        assertFalse(GroupVoiceBar.anyoneSpeaking(State.Joining(ref)))
    }
}
