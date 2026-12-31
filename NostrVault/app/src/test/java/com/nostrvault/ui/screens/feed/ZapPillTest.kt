package com.nostrvault.ui.screens.feed

import com.nostrvault.data.model.ZapDay
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Where the bolt stands in the lightning pill, what a tap opens, and the words. */
class ZapPillTest {
    private val w = 352f
    private fun x(toYou: Long?, sent: Long?) = ZapPillShape.boltX(w, toYou, sent)

    @Test fun `the bolt stands at the share that came to you`() {
        assertEquals(5 + 342 * 0.75f, x(300, 100), 0.01f)
        assertEquals(w / 2, x(50, 50), 0.01f)
    }

    @Test fun `a few sats next to many stay wide enough to tap`() {
        assertEquals(w - 5 - 32, x(48_200, 21), 0.01f)
        assertEquals(5 + 32f, x(21, 48_200), 0.01f)
        assertEquals(ZapSide.SENT, ZapPillShape.sideAt(w - 20, w, 48_200, 21))
    }

    @Test fun `one side alone fills it, and no zaps leaves it empty`() {
        assertEquals(w - 5 - 13, x(10, 0), 0.01f)
        assertEquals(5 + 13f, x(0, 10), 0.01f)
        assertEquals(w / 2, x(0, 0), 0.01f)
        assertEquals(ZapSide.TO_YOU, ZapPillShape.sideAt(w - 2, w, 10, 0))
        assertEquals(ZapSide.SENT, ZapPillShape.sideAt(2f, w, 0, 10))
        assertNull(ZapPillShape.sideAt(20f, w, 0, 0))
    }

    @Test fun `never a ratio when a side is unknown`() {
        assertEquals(w / 2, x(21_410, null), 0.01f)
        assertEquals(w / 2, x(null, 5), 0.01f)
        assertEquals(ZapSide.SENT, ZapPillShape.sideAt(w - 20, w, 21_410, null))
    }

    @Test fun `TalkBack reads the numbers`() {
        assertEquals("${"%,d".format(21_410)} sats zapped to you, last 24 hours", ZapWords.spoken(ZapSide.TO_YOU, 21_410))
        assertEquals("Couldn’t check zaps you sent. Try again", ZapWords.spoken(ZapSide.SENT, null))
    }

    @Test fun `a row says who and what for`() {
        val zap = ZapDay.Zap("k", 21, 0, person = "p", postId = "e")
        assertEquals("on: New bread", ZapRowWords.about(zap, ZapSide.SENT, "New bread"))
        assertEquals("“Nice”", ZapRowWords.about(zap.copy(comment = "Nice"), ZapSide.SENT, "New bread"))
        assertEquals("on their profile", ZapRowWords.about(zap.copy(postId = null), ZapSide.SENT, null))
        assertEquals("Zap sent", ZapRowWords.title(zap.copy(person = null, origin = ZapDay.Origin.LOG), null))
    }
}
