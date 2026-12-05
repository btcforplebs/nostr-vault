package com.nostrvault.ui.screens.live

import androidx.media3.common.Player
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** A live stream gets no speed, jumps or seeking: only play / pause and the edge (Logen 2026-12-05). */
class LivePlayerCommandsTest {

    // Player.Commands sits on SparseBooleanArray, a stub on the JVM, so the
    // rules are checked through allows(), which the filter and the player use.

    @Test fun speedJumpsAndSeekingAreWithheld() {
        for (c in listOf(
            Player.COMMAND_SET_SPEED_AND_PITCH,
            Player.COMMAND_SEEK_BACK,
            Player.COMMAND_SEEK_FORWARD,
            Player.COMMAND_SEEK_IN_CURRENT_MEDIA_ITEM,
            Player.COMMAND_SEEK_TO_PREVIOUS,
            Player.COMMAND_SEEK_TO_NEXT,
        )) {
            assertFalse("command $c", LivePlayerCommands.allows(c))
        }
    }

    @Test fun playPauseAndRejoiningTheEdgeStay() {
        for (c in listOf(Player.COMMAND_PLAY_PAUSE, Player.COMMAND_SEEK_TO_DEFAULT_POSITION, Player.COMMAND_SET_VOLUME, Player.COMMAND_GET_CURRENT_MEDIA_ITEM)) {
            assertTrue("command $c", LivePlayerCommands.allows(c))
        }
    }

    @Test fun bothLivePlayerViewsUseTheLiveControllerAndBadge() {
        for (path in listOf(
            "src/main/java/com/nostrvault/ui/screens/LiveStreamScreen.kt",
            "src/main/java/com/nostrvault/ui/screens/live/LiveFullScreen.kt",
        )) {
            val src = File(path).readText()
            assertTrue("$path shows the stream through showLive", src.contains("showLive(player)"))
            assertTrue("$path shows the LIVE badge", src.contains("LivePlayerBadge("))
            assertFalse("$path hands PlayerView the raw player", src.contains("this.player = player"))
        }
    }
}
