package com.nostrvault.ui.components

import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Zapathon mode: every confirmed zap's storm plays whole, however many stack up. */
class ZapStormTest {

    private val stage = Rect(0f, 0f, 1080f, 2400f)

    @Test fun `a storm lands on the post's bolt while it is on screen`() {
        val bolt = Rect(900f, 1200f, 940f, 1240f)
        assertEquals(Offset(920f, 1220f), ZapStorm.end(bolt, Offset(1f, 1f), stage))
    }

    @Test fun `a post that scrolled away mid-storm keeps its last spot`() {
        assertEquals(Offset(300f, 400f), ZapStorm.end(null, Offset(300f, 400f), stage))
        assertEquals(Offset(300f, 400f), ZapStorm.end(Rect.Zero, Offset(300f, 400f), stage))
    }

    @Test fun `a post already gone when the wallet answered is struck mid-screen`() {
        // Before, this zap got no storm at all.
        assertEquals(stage.center, ZapStorm.end(null, null, stage))
    }

    @Test fun `the strike takes off from the avatar, else where it usually sits`() {
        val avatar = Rect(520f, 2280f, 560f, 2320f)
        assertEquals(avatar, ZapStorm.origin(avatar, stage, 12f, 64f))
        assertEquals(Rect(528f, 2324f, 552f, 2348f), ZapStorm.origin(null, stage, 12f, 64f))
        assertEquals(Rect.Zero, ZapStorm.origin(null, Rect.Zero, 12f, 64f))
    }

    @Test fun `ten storms in a row all play and share one edge glow`() {
        // Ten zaps 150 ms apart: every one is still on screen, none cut short.
        val now = 1.5
        val elapsed = List(10) { now - it * 0.15 }.filter { it >= 0 }
        assertEquals(10, elapsed.size)
        val screen = ZapStorm.screen(elapsed)
        assertTrue(screen.edge in 0f..1f)
        assertTrue(screen.edge > 0f)
    }

    @Test fun `stacked storms never add up past one full glow`() {
        // Five strikes landing at once glow no brighter than one.
        val peak = ZapBolt.STRIKE_AT + ZapBolt.GLOW_LIFE * 0.1
        val one = ZapStorm.screen(listOf(peak))
        val five = ZapStorm.screen(List(5) { peak })
        assertEquals(one.edge, five.edge, 1e-6f)
        assertEquals(1f, five.edge, 1e-6f)
    }

    @Test fun `a new storm restarts the glow while an old one fades`() {
        val fading = ZapBolt.STRIKE_AT + ZapBolt.GLOW_LIFE * 0.9
        val fresh = ZapBolt.STRIKE_AT + ZapBolt.GLOW_LIFE * 0.1
        assertTrue(ZapStorm.screen(listOf(fading)).edge < 0.2f)
        assertEquals(1f, ZapStorm.screen(listOf(fading, fresh)).edge, 1e-6f)
    }

    @Test fun `the flash comes with each strike and nothing before it`() {
        assertTrue(ZapStorm.screen(listOf(10.0, ZapBolt.STRIKE_AT)).flash)
        assertFalse(ZapStorm.screen(listOf(0.1)).flash)
        assertEquals(ZapStorm.Screen(false, 0f), ZapStorm.screen(emptyList()))
    }
}
