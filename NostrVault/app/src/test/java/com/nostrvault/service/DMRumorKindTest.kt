package com.nostrvault.service

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class DMRumorKindTest {
    @Test
    fun `only kind 14 and 15 are bubbles`() {
        assertTrue(DMRumorKind.of(14).isBubble)
        assertTrue(DMRumorKind.of(15).isBubble)
        for (k in listOf(7, 5, 1, 13, 1059, 16, null)) assertFalse("kind $k", DMRumorKind.of(k).isBubble)
    }

    @Test
    fun `a sealed kind 7 is a reaction, not a message`() {
        assertEquals(DMRumorKind.REACTION, DMRumorKind.of(7))
    }

    @Test
    fun `the gift wrap reader checks the kind before filing a message`() {
        val src = java.io.File("src/main/java/com/nostrvault/service/dm/DMServiceGiftWrap.kt").readText()
        val guard = src.indexOf("if (!rumorKind.isBubble) return@withContext true")
        assertTrue("guard missing", guard >= 0)
        assertTrue("guard must come before the message is built", guard < src.indexOf("val message = DMMessage("))
        val reaction = src.indexOf("receiveDMReaction(rumorObj, senderPubkey, me, generation)")
        assertTrue("a reaction is filed and returns before the message is built", reaction in 0 until guard)
    }
}
