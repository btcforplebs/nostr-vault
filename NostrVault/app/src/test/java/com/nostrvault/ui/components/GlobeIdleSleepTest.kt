package com.nostrvault.ui.components

import com.nostrvault.data.model.GlobeCamera
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The WOT tab's globe sleeps once left alone (NV_WOT_GLOBE_PERF_REVIEW_2026_11_28
 * finding 1): it drifted at ~15 fps forever because the tab passed
 * keepsDrifting. Every globe now drifts, then lets its frame clock stop
 * [GlobeCamera.SLEEP_AFTER] after the last touch (iOS #2186).
 */
class GlobeIdleSleepTest {
    /** Runs the frame clock at 30 fps from [from] to [to], as TrustGlobe's loop does while awake. */
    private fun GlobeScene.run(from: Double, to: Double) {
        var t = from
        while (t <= to && awake) { tick(t); t += 1.0 / 30 }
    }

    @Test fun idleFor25SecondsTheGlobeSleeps() {
        val scene = GlobeScene(phone = true)
        scene.camera.touch(100.0)
        scene.run(100.0, 125.0)
        assertFalse("untouched 25 s, the frame clock must stop", scene.awake)
    }

    @Test fun tenSecondsAfterATouchItIsStillDrifting() {
        val scene = GlobeScene(phone = true)
        scene.camera.touch(100.0)
        scene.run(100.0, 110.0)
        assertTrue("it drifts for a while after a touch", scene.awake)
    }

    @Test fun aGlobeThatKeepsDriftingNeverSleeps() {
        // What the WOT tab did before: the gate must be able to fail.
        val scene = GlobeScene(phone = true)
        scene.camera.keepsDrifting = true
        scene.camera.touch(100.0)
        scene.run(100.0, 125.0)
        assertTrue(scene.awake)
    }
}
