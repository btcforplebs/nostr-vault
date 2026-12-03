package com.nostrvault.ui.components

import com.nostrvault.vaultguide.FillYourFeedPhase
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class LiteMediaTest {
    @Test
    fun slowIsAKnownLowEstimateOrDataSaver() {
        assertTrue(LiteMedia.isSlow(downKbps = 500, dataSaverOn = false))
        assertFalse(LiteMedia.isSlow(downKbps = 50_000, dataSaverOn = false))
        // Unknown (0) is not slow on its own.
        assertFalse(LiteMedia.isSlow(downKbps = 0, dataSaverOn = false))
        assertTrue(LiteMedia.isSlow(downKbps = 50_000, dataSaverOn = true))
    }

    @Test
    fun onDuringTheGuideUnderFiveAndOnSlowLinks() {
        assertTrue(LiteMedia.isOn(FillYourFeedPhase.BROWSING, locked = false, slow = false))
        assertTrue(LiteMedia.isOn(FillYourFeedPhase.OFF, locked = true, slow = false))
        assertTrue(LiteMedia.isOn(FillYourFeedPhase.OFF, locked = false, slow = true))
        assertFalse(LiteMedia.isOn(FillYourFeedPhase.OFF, locked = false, slow = false))
    }

    @Test
    fun aVideoShowsItsPosterOrNothing() {
        val v = "https://x.test/clip.mp4"
        val tags = listOf(listOf("imeta", "url $v", "image https://x.test/poster.jpg"))
        assertEquals("https://x.test/poster.jpg", LiteMedia.imageModel(tags, v))
        // No poster: never the video itself (Coil would download it for a frame).
        assertNull(LiteMedia.imageModel(emptyList(), v))
    }

    @Test
    fun aPhotoUsesItsThumbWhenGiven() {
        val p = "https://x.test/big.jpg"
        assertEquals("https://x.test/small.jpg",
            LiteMedia.imageModel(listOf(listOf("imeta", "url $p", "thumb https://x.test/small.jpg")), p))
        assertEquals(p, LiteMedia.imageModel(emptyList(), p))
        // Only a web thumb, never file: or content:.
        assertEquals(p, LiteMedia.imageModel(listOf(listOf("imeta", "url $p", "thumb file:///etc/x")), p))
    }
}
