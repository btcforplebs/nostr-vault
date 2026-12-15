package com.nostrvault.data.model

import com.nostrvault.data.model.ReactionBurst.Arrival
import com.nostrvault.data.model.ReactionBurst.Burst
import com.nostrvault.data.model.ReactionBurst.add
import com.nostrvault.data.model.ReactionBurst.live
import com.nostrvault.data.model.ReactionBurst.nextFade
import com.nostrvault.data.model.ReactionBurst.oneEmoji
import com.nostrvault.data.model.ReactionBurst.quickBar
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Port of web test/reactions.test.mjs (#3302): the same numbers and cases on Android. */
class ReactionBurstTest {
    private val a = "a".repeat(64)
    private val b = "b".repeat(64)
    private val c = "c".repeat(64)
    private var n = 0
    private fun r(from: String, emoji: String, at: Long = 0, mine: Boolean = false) = Arrival("id${n++}", from, emoji, at, mine)

    @Test fun contractNumbers() {
        assertEquals("[5, 2000, 3000, 4, 10000, 300, 3, 20, 2000]", listOf(
            ReactionBurst.SENDER_MAX, ReactionBurst.SENDER_WINDOW_MS, ReactionBurst.GROUP_MS, ReactionBurst.MAX_BUBBLES,
            ReactionBurst.BACKLOG_MS, ReactionBurst.SEND_GAP_MS, ReactionBurst.FACES, ReactionBurst.BURST_MAX, ReactionBurst.MEMORY_MAX,
        ).toString())
    }

    @Test fun oneEmojiOnly() {
        assertEquals("🔥", oneEmoji("🔥"))
        assertEquals("👍🏽", oneEmoji("👍🏽"))
        assertEquals("🏳️‍🌈", oneEmoji("🏳️‍🌈"))
        assertEquals("❤️", oneEmoji("❤️"))
        for (bad in listOf("", "a", "🔥🔥", "<b>🔥</b>", "+", "🔥".repeat(20), null)) assertEquals(bad.toString(), "", oneEmoji(bad))
    }

    @Test fun dedupeById() {
        val burst = Burst()
        val x = r(a, "🔥")
        assertTrue(add(burst, x, 0))
        assertFalse(add(burst, x.copy(), 10))
        assertEquals(1, live(burst, 10)[0].count)
    }

    @Test fun perSenderCap() {
        val burst = Burst()
        assertEquals(listOf(true, true, true, true, true, false, false), listOf(0L, 100, 200, 300, 400, 500, 600).map { add(burst, r(a, "🔥"), it) })
        assertTrue("another person isn't held back", add(burst, r(b, "🔥"), 700))
        assertTrue("the first one is out of the window", add(burst, r(a, "🔥"), 2100))
    }

    @Test fun sameEmojiFoldsAndRestartsFade() {
        val burst = Burst()
        listOf(a, b, c, "d".repeat(64)).forEachIndexed { i, pk -> add(burst, r(pk, "🔥", i * 1000L), i * 1000L) }
        val up = live(burst, 3000)
        assertEquals(1, up.size); assertEquals(4, up[0].count); assertEquals(listOf(a, b, c), up[0].faces)
        assertEquals(3000L, nextFade(burst, 3000))
        assertEquals(0, live(burst, 6000).size); assertNull(nextFade(burst, 6000))
        add(burst, r(a, "🔥", 7000), 7000)
        assertEquals(1, live(burst, 7000)[0].count)
    }

    @Test fun atMostFourBubbles() {
        val burst = Burst()
        add(burst, r(a, "🔥"), 0); add(burst, r(b, "🔥"), 10)
        add(burst, r(a, "😂"), 20); add(burst, r(a, "👏"), 30); add(burst, r(b, "❤️"), 40)
        add(burst, r(c, "😮"), 50)
        assertEquals(listOf("🔥", "👏", "❤️", "😮"), live(burst, 60).map { it.emoji })
    }

    @Test fun backlogNeverFloatsButMineDoes() {
        val burst = Burst()
        assertFalse(add(burst, r(a, "🔥", 0), 10001))
        assertTrue(add(burst, r(a, "🔥", 5000), 10001))
        assertTrue(add(burst, r(b, "😂", 0, mine = true), 20000))
        assertTrue(live(burst, 20000).first { it.emoji == "😂" }.mine)
    }

    @Test fun sendThrottle() {
        val gate = ReactionBurst.SendGate()
        assertEquals(listOf(true, false, false, true, false, true), listOf(0L, 100, 299, 300, 500, 600).map(gate::allow))
    }

    @Test fun quickBarDefaultFirst() {
        assertEquals(listOf("❤️", "🔥", "😂", "👏", "😮", "🎉"), quickBar("❤️"))
        assertEquals(listOf("🚀", "🔥", "😂", "👏", "❤️", "😮"), quickBar("🚀"))
        assertEquals("not an emoji falls back to ❤️", "❤️", quickBar("+").first())
    }

    @Test fun globalCapButYoursAlwaysGo() {
        val burst = Burst()
        val took = (0 until 30).count { add(burst, r("%064x".format(it), "🔥"), 500) }
        assertEquals(20, took)
        assertTrue(add(burst, r(a, "😂", 500, mine = true), 500))
    }

    @Test fun freshKeyFloodStaysBounded() {
        val burst = Burst()
        var shown = 0
        for (i in 0 until 5000) {
            val now = i * 10L // 100 per second
            val at = if (i % 3 == 0) now - 20_000 else now // a third through the backlog path
            if (add(burst, Arrival("f$i", "%064x".format(i), "🔥", at), now)) shown++
        }
        assertTrue("seen ${burst.seenCount}", burst.seenCount <= 2001)
        assertTrue("senders ${burst.senderCount}", burst.senderCount <= 2001)
        assertTrue("shown $shown", shown <= 1001)
        assertTrue(add(burst, Arrival("mine", a, "❤️", 50_000, mine = true), 50_000))
    }
}

/** Voice rooms: a reaction shows on its sender's face and fades; same caps; one per sender + nonce. */
class ReactionBurstFacesTest {
    private val a = "a".repeat(64)
    private fun arr(id: String, from: String = a, e: String = "🔥", at: Long = 0L, image: String? = null) =
        ReactionBurst.Arrival(id, from, e, at, image = image)

    @Test fun showsOnTheSendersFaceThenFades() {
        val f = ReactionBurst.Faces()
        assertTrue(ReactionBurst.addFace(f, arr("$a:1"), 0L))
        assertEquals("🔥", f.shown[a]!!.emoji)
        assertEquals(ReactionBurst.FACE_MS, ReactionBurst.nextFaceFade(f, 0L))
        assertTrue(ReactionBurst.addFace(f, arr("$a:2", e = "👏", at = 1_000L), 1_000L))
        assertEquals("a new send replaces it and restarts", "$a:2", f.shown[a]!!.key)
        assertTrue(ReactionBurst.liveFaces(f, 1_000L + ReactionBurst.FACE_MS).isEmpty())
        assertNull(ReactionBurst.nextFaceFade(ReactionBurst.Faces(), 0L))
    }

    @Test fun sameSenderAndNonceShowsOnce() {
        val f = ReactionBurst.Faces()
        assertTrue(ReactionBurst.addFace(f, arr("$a:n1"), 0L))
        assertFalse("a repeat id", ReactionBurst.addFace(f, arr("$a:n1"), 10L))
    }

    @Test fun capOfFivePerTwoSeconds() {
        val f = ReactionBurst.Faces()
        for (i in 0 until 5) assertTrue(ReactionBurst.addFace(f, arr("$a:$i", at = i * 10L), i * 10L))
        assertFalse(ReactionBurst.addFace(f, arr("$a:6", at = 60L), 60L))
        assertTrue(ReactionBurst.addFace(f, arr("$a:7", at = 2_100L), 2_100L))
    }

    @Test fun customNeedsAnHttpsImage() {
        val f = ReactionBurst.Faces()
        assertFalse(ReactionBurst.addFace(f, arr("$a:1", e = ":parrot:", image = "http://x.org/p.gif"), 0L))
        assertFalse(ReactionBurst.addFace(f, arr("$a:2", e = ":parrot:"), 0L))
        assertFalse("LAN image", ReactionBurst.addFace(f, arr("$a:4", e = ":parrot:", image = "https://192.168.4.1/p.gif"), 0L))
        assertTrue(ReactionBurst.addFace(f, arr("$a:3", e = ":parrot:", image = "https://x.org/p.gif"), 0L))
        assertEquals("https://x.org/p.gif", f.shown[a]!!.image)
    }

    @Test fun ownSendGate() {
        val g = ReactionBurst.RoomSendGate()
        assertTrue(g.allow(0L))
        assertFalse("300 ms gap", g.allow(100L))
        for (t in listOf(300L, 600L, 900L, 1_200L)) assertTrue(g.allow(t))
        assertFalse("5 in 2 s", g.allow(1_500L))
        assertTrue(g.allow(2_000L))
    }
}
