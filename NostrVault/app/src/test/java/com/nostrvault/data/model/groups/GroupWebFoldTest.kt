package com.nostrvault.data.model.groups

import com.nostrvault.data.model.groups.GroupWebFold.Fold
import org.junit.Assert.assertEquals
import org.junit.Test

/** Group messages from outside your web fold behind Reveal (Apple GroupWebFoldTests). */
class GroupWebFoldTest {
    private val me = "a".repeat(64)
    private val friend = "b".repeat(64)
    private val stranger = "c".repeat(64)
    private val blockedKey = "d".repeat(64)
    private val otherAccount = "e".repeat(64)

    private fun msg(sender: String, id: String = "m-$sender", fromMe: Boolean = false) =
        GroupMessage(id = id, senderPubkey = sender, content = "hi", createdAt = 1, kind = 9, isFromMe = fromMe)

    private fun fold(
        m: GroupMessage,
        trusted: Set<String>? = setOf(friend),
        blocked: Set<String> = setOf(blockedKey),
        revealed: Set<String> = emptySet(),
    ) = GroupWebFold.fold(m, trusted, blocked, setOf(me, otherAccount), revealed)

    @Test fun youAndYourWebShow() {
        assertEquals(Fold.SHOWN, fold(msg(me, fromMe = true)))
        assertEquals(Fold.SHOWN, fold(msg(otherAccount)))
        assertEquals(Fold.SHOWN, fold(msg(friend)))
    }

    @Test fun strangersFoldAndBlockedFoldWithTheirOwnLabel() {
        assertEquals(Fold.OUTSIDE, fold(msg(stranger)))
        assertEquals(Fold.BLOCKED, fold(msg(blockedKey)))
        // Blocked wins even if someone in your web vouches for them.
        assertEquals(Fold.BLOCKED, fold(msg(blockedKey), trusted = setOf(blockedKey)))
    }

    @Test fun uppercaseSenderStillMatches() {
        assertEquals(Fold.SHOWN, fold(msg(friend.uppercase()).copy(senderPubkey = friend.uppercase()), trusted = setOf(friend)))
        assertEquals(Fold.BLOCKED, fold(msg(blockedKey.uppercase())))
    }

    @Test fun webNotLoadedFailsClosed() {
        assertEquals(Fold.OUTSIDE, fold(msg(friend), trusted = emptySet()))
        assertEquals(Fold.SHOWN, fold(msg(me, fromMe = true), trusted = emptySet()))
    }

    @Test fun revealOpensOnlyThatMessage() {
        val a = msg(stranger, id = "1")
        val b = msg(stranger, id = "2")
        assertEquals(Fold.SHOWN, fold(a, revealed = setOf("1")))
        assertEquals(Fold.OUTSIDE, fold(b, revealed = setOf("1")))
        assertEquals(Fold.SHOWN, fold(msg(blockedKey, id = "3"), revealed = setOf("3")))
    }

    @Test fun labelsSayWhatIsHidden() {
        assertEquals("Message from outside your web", GroupWebFold.label(Fold.OUTSIDE, true, 0, 0))
        assertEquals("Message from outside your web", GroupWebFold.label(Fold.OUTSIDE, false, 0, 0))
        assertEquals("Photo from outside your web", GroupWebFold.label(Fold.OUTSIDE, false, 1, 0))
        assertEquals("2 photos, video and message from outside your web", GroupWebFold.label(Fold.OUTSIDE, true, 2, 1))
        assertEquals("2 videos from someone blocked or muted", GroupWebFold.label(Fold.BLOCKED, false, 0, 2))
        assertEquals("Photo and message from someone blocked or muted", GroupWebFold.label(Fold.BLOCKED, true, 1, 0))
    }

    @Test fun outsideLineNeverCarriesFoldedWords() {
        assertEquals("secret words", GroupWebFold.outsideLine(Fold.SHOWN, "secret words", true, 0, 0))
        assertEquals("Message from outside your web", GroupWebFold.outsideLine(Fold.OUTSIDE, "secret words", true, 0, 0))
        assertEquals("Photo from someone blocked or muted", GroupWebFold.outsideLine(Fold.BLOCKED, "https://x/a.jpg", false, 1, 0))
    }
}
