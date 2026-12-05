package com.nostrvault.ui.components

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * The viewer's player and the reopened minimized clip draw one rail
 * (VideoControlRail), so a control added there reaches both: the minimized
 * clip once kept a second copy of the rail that fell behind.
 */
class VideoControlRailUseTest {
    private fun source(name: String) = File("src/main/java/com/nostrvault/ui/components/$name").readText()

    private fun calls(src: String, call: String) = src.split(call).size - 1

    @Test fun bothPlayersUseTheOneRailWithJumpsAndSpeed() {
        for (name in listOf("VideoPlayer.kt", "SharedVideoPlayer.kt")) {
            val src = source(name)
            assertEquals("$name draws the rail once", 1, calls(src, "VideoControlRail("))
            assertTrue("$name passes jumps and speed", src.contains("extras = VideoRailExtras("))
            assertEquals("$name keeps no scrubber of its own", 0, calls(src, "ThinSeekBar("))
        }
    }
}
