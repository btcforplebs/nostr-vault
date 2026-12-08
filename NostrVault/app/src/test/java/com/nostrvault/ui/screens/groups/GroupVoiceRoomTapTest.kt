package com.nostrvault.ui.screens.groups

import com.nostrvault.service.groups.GroupVoiceService.Person
import com.nostrvault.ui.navigation.Screen
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * A tap on a person in the voice room opens their profile (pushed over the
 * room, so Back returns to it). A LiveKit identity that isn't a Nostr key
 * has no profile, so its tile does nothing. Apple twin: GroupVoiceRoomView
 * person(_:); web twin: GroupVoiceRoom.jsx author-link.
 */
class GroupVoiceRoomTapTest {
    private val pk = "a".repeat(64)

    @Test fun tapOpensThatPersonsProfile() {
        val alice = Person("$pk:x1", pk, isMe = false, speaking = false, micOn = true)
        assertEquals(pk, GroupVoiceBar.profileTarget(alice))
        assertEquals("profile/$pk", Screen.Profile.createRoute(GroupVoiceBar.profileTarget(alice)!!))
    }

    @Test fun ownTileOpensOwnProfile() {
        val me = Person("$pk:me", pk, isMe = true, speaking = true, micOn = true)
        assertEquals(pk, GroupVoiceBar.profileTarget(me))
    }

    @Test fun identityWithoutAKeyDoesNothing() {
        assertNull(GroupVoiceBar.profileTarget(Person("bot-7", null, isMe = false, speaking = false, micOn = true)))
        assertNull(GroupVoiceBar.profileTarget(Person("blank", "", isMe = false, speaking = false, micOn = true)))
    }

    @Test fun tileReadsNameAndState() {
        assertEquals("Alice", GroupVoiceBar.tileLabel(Person("i", pk, false, speaking = false, micOn = true), "Alice"))
        assertEquals("Alice, talking", GroupVoiceBar.tileLabel(Person("i", pk, false, speaking = true, micOn = true), "Alice"))
        assertEquals("Alice, muted", GroupVoiceBar.tileLabel(Person("i", pk, false, speaking = false, micOn = false), "Alice"))
    }
}
