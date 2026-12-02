package com.nostrvault.service

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class LiveChatRejoinTest {
    private val address = "30311:" + "a".repeat(64) + ":d1"
    private fun entry(id: String, at: Long) = LiveChatService.ChatEntry(id, "b".repeat(64), "hi", at)

    @Test fun `a first join asks for the whole backlog`() {
        val req = LiveChatService.chatReq("chat-1", address, since = null)
        assertFalse(req.contains("since"))
        assertEquals(
            """["REQ","chat-1",{"kinds":[1311,9735],"#a":["$address"],"limit":100}]""",
            req,
        )
    }

    @Test fun `a rejoin asks only from since`() {
        val req = LiveChatService.chatReq("chat-2", address, since = 1_700_000_000)
        assertTrue(req.contains(""""since":1700000000,"limit":100"""))
    }

    @Test fun `rejoin starts a minute before the newest kept line`() {
        val kept = listOf(entry("x", 1_700_000_100), entry("y", 1_700_000_500), entry("z", 1_700_000_300))
        assertEquals(1_700_000_440L, LiveChatService.rejoinSince(kept))
    }

    @Test fun `no kept lines means the whole backlog`() {
        assertNull(LiveChatService.rejoinSince(emptyList()))
    }
}
