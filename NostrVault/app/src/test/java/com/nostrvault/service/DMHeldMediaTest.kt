package com.nostrvault.service

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** When a conversation's pictures and videos wait for a tap: exactly while it is under Requests. */
class DMHeldMediaTest {
    private val me = "a".repeat(64)
    private val stranger = "b".repeat(64)
    private fun talk(vararg mine: Boolean) = listOf(
        DMConversation(stranger, mine.mapIndexed { i, m -> DMMessage("m$i", "hi", i.toLong(), if (m) me else stranger, isFromMe = m) }),
    )

    @Test fun aStrangersWait() = assertTrue(DMHeldMedia.holds(stranger, talk(false, false), emptySet(), me))

    @Test fun someoneInYourWebDoesNot() = assertFalse(DMHeldMedia.holds(stranger, talk(false), setOf(stranger), me))

    @Test fun onceYouWroteBackTheyLoad() = assertFalse(DMHeldMedia.holds(stranger, talk(false, true), emptySet(), me))

    @Test fun heldUntilTheConversationIsKnown() = assertTrue(DMHeldMedia.holds(stranger, emptyList(), emptySet(), me))
}
