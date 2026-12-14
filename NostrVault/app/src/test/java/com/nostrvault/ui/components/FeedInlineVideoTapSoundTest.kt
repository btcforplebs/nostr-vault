package com.nostrvault.ui.components

import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Logen 12-14: with autoplay off every feed video starts from a tap, and a
 * tap on play is a choice to watch, so the inline player plays with sound.
 */
class FeedInlineVideoTapSoundTest {
    @Test
    fun aTapOnPlayUnmutesBeforePlaying() {
        val src = File("src/main/java/com/nostrvault/ui/components/FeedInlineVideo.kt").readText()
        val effect = src.substringAfter("LaunchedEffect(player, play) {").substringBefore("player.playWhenReady = play")
        assertTrue("the play effect unmutes", effect.contains("muted = false"))
        assertTrue("the play effect turns the volume up", effect.contains("player.volume = 1f"))
        assertTrue("the play effect takes audio focus", effect.contains("player.claimSound(true)"))
    }
}
