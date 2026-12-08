package com.nostrvault.service

import com.nostrvault.data.model.LiveStream
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The stream's kind 7: its REQ, tags and accept rules. Web twin: live-reactions.js (#3302). */
class LiveReactionsTest {
    private val host = "1".repeat(64)
    private val fan = "2".repeat(64)
    private val address = "30311:$host:show"
    private val now = 1_000_000L

    private fun msg(sub: String = "r1", kind: Int = 7, content: String = "🔥", at: Long = now, a: String = address, pubkey: String = fan, id: String = "e".repeat(64)) =
        """["EVENT","$sub",{"id":"$id","pubkey":"$pubkey","created_at":$at,"kind":$kind,"tags":[["a","$a"]],"content":"$content","sig":"00"}]"""

    @Test fun reqIsItsOwnWithSinceAndLimit() {
        assertEquals("""["REQ","r1",{"kinds":[7],"#a":["$address"],"since":${now - 60},"limit":50}]""", LiveReactions.req("r1", address, now - LiveReactions.SLACK_S))
    }

    @Test fun acceptsAValidReaction() {
        val r = LiveReactions.parse(msg(), "r1", address, now, me = null) { true }!!
        assertEquals(fan, r.from); assertEquals("🔥", r.emoji); assertEquals(now * 1000, r.at)
    }

    @Test fun dropsWhatMustNotFloat() {
        val ok = { _: String -> true }
        assertNull("other sub", LiveReactions.parse(msg(sub = "chat"), "r1", address, now, null, verify = ok))
        assertNull("not kind 7", LiveReactions.parse(msg(kind = 1311), "r1", address, now, null, verify = ok))
        assertNull("other stream", LiveReactions.parse(msg(a = "30311:$host:other"), "r1", address, now, null, verify = ok))
        assertNull("from the future", LiveReactions.parse(msg(at = now + 61), "r1", address, now, null, verify = ok))
        assertNull("older than 10 s", LiveReactions.parse(msg(at = now - 11), "r1", address, now, null, verify = ok))
        assertNull("text", LiveReactions.parse(msg(content = "hello"), "r1", address, now, null, verify = ok))
        assertNull("bad signature", LiveReactions.parse(msg(), "r1", address, now, null) { false })
        assertNull("seen already", LiveReactions.parse(msg(), "r1", address, now, null, seen = { true }, verify = ok))
    }

    @Test fun staleOnesSkipTheSignatureCheckButYoursStay() {
        var checked = 0
        assertNull(LiveReactions.parse(msg(at = now - 30), "r1", address, now, null) { checked++; true })
        assertEquals(0, checked)
        val mine = LiveReactions.parse(msg(at = now - 30), "r1", address, now, me = fan) { true }
        assertTrue(mine!!.mine)
    }

    @Test fun tagsAreTheNip25Shape() {
        val s = LiveStream(hostPubkey = host, identifier = "show", createdAt = 0, title = null, summary = null, imageUrl = null, streamingUrl = null, status = null, participants = null)
        assertEquals(listOf(listOf("a", s.address, "wss://relay.example"), listOf("p", host), listOf("k", "30311")), LiveReactions.tags(s, "wss://relay.example"))
    }
}
