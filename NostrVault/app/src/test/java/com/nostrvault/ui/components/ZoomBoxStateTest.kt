package com.nostrvault.ui.components

import androidx.compose.runtime.BroadcastFrameClock
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.unit.IntSize
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancel
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The zoom's springs move what the box draws, frame by frame (they used to jump at the end). */
class ZoomBoxStateTest {
    private val clock = BroadcastFrameClock()
    private val scope = CoroutineScope(Dispatchers.Unconfined + clock + Job())
    private val zoom = ZoomBoxState().apply { containerSize = IntSize(1000, 2000) }
    private var now = 0L

    private fun frames(n: Int) = repeat(n) { now += 16_000_000L; clock.sendFrame(now) }
    private fun settleAll() { var n = 0; while (zoom.isAnimating && n++ < 300) frames(1) }

    @After fun tearDown() = scope.cancel()

    @Test fun `a double tap grows on every frame up to 2x`() {
        zoom.toggleZoom(Offset(500f, 1000f), scope)
        frames(4)
        assertTrue("${zoom.scale}", zoom.scale > 1f && zoom.scale < 2f)
        settleAll()
        assertEquals(2f, zoom.scale, 0f)
    }

    @Test fun `it zooms in on the tapped point, inside the edges`() {
        zoom.toggleZoom(Offset(0f, 500f), scope)
        settleAll()
        assertEquals(500f, zoom.offsetX, 0f)
        assertEquals(500f, zoom.offsetY, 0f)
    }

    @Test fun `a second double tap on the way turns it round from where it is`() {
        zoom.toggleZoom(Offset(500f, 1000f), scope)
        frames(4)
        val at = zoom.scale
        zoom.toggleZoom(Offset(500f, 1000f), scope)
        assertEquals(at, zoom.scale, 0f)
        settleAll()
        assertEquals(1f, zoom.scale, 0f)
    }

    @Test fun `a pinch under 1x springs back over several frames`() {
        zoom.pinch(0.8f, Offset.Zero)
        assertEquals(0.8f, zoom.scale, 0.001f)
        zoom.settle(scope)
        frames(3)
        assertTrue("${zoom.scale}", zoom.scale > 0.8f && zoom.scale < 1f)
        settleAll()
        assertEquals(1f, zoom.scale, 0f)
    }

    @Test fun `pinch and pan stay inside their limits`() {
        zoom.pinch(0.1f, Offset.Zero)
        assertEquals(0.7f, zoom.scale, 0.001f)
        zoom.pinch(100f, Offset.Zero)
        assertEquals(3f, zoom.scale, 0f)
        zoom.pan(Offset(5000f, -9000f))
        assertEquals(1000f, zoom.offsetX, 0f)
        assertEquals(-2000f, zoom.offsetY, 0f)
        // Pinching back down brings it in from the edge with the picture.
        zoom.pinch(0.5f, Offset.Zero)
        assertEquals(250f, zoom.offsetX, 0.01f)
    }

    @Test fun `a finger stops the spring where it is`() {
        zoom.toggleZoom(Offset(500f, 1000f), scope)
        frames(4)
        val at = zoom.scale
        zoom.pan(Offset(1f, 1f))
        frames(4)
        assertFalse(zoom.isAnimating)
        assertEquals(at, zoom.scale, 0f)
    }

    @Test fun `lifting the finger of a double tap does not stop its zoom`() {
        zoom.toggleZoom(Offset(500f, 1000f), scope)
        frames(1)
        zoom.settle(scope)
        settleAll()
        assertEquals(2f, zoom.scale, 0f)
    }

    @Test fun `picture-in-picture drops the zoom at once`() {
        zoom.toggleZoom(Offset(0f, 0f), scope)
        frames(3)
        zoom.reset()
        frames(3)
        assertEquals(1f, zoom.scale, 0f)
        assertEquals(0f, zoom.offsetX, 0f)
    }
}
