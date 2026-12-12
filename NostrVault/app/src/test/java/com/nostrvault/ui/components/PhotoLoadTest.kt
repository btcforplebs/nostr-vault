package com.nostrvault.ui.components

import com.nostrvault.data.model.MediaPolicy.PhotoPurpose
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class PhotoLoadTest {
    private val big = listOf(listOf("imeta", "url https://a.test/big.jpg", "size 9000000"))
    private val withSmall = listOf(listOf("imeta", "url https://a.test/p.jpg", "size 9000000", "thumb https://a.test/p-s.jpg"))

    @Test
    fun lowDataOffLoadsAsToday() {
        assertEquals("https://a.test/big.jpg", photoLoad("https://a.test/big.jpg", big, PhotoPurpose.FEED, lowData = false, tapped = false).model)
        assertEquals("https://a.test/p.jpg", photoLoad("https://a.test/p.jpg", withSmall, PhotoPurpose.FEED, false, false).model)
        // A grid tile takes the small copy.
        assertEquals("https://a.test/p-s.jpg", photoLoad("https://a.test/p.jpg", withSmall, PhotoPurpose.GRID, false, false).model)
    }

    @Test
    fun lowDataTapsBigPhotosAndCapsUnknownOnes() {
        val tap = photoLoad("https://a.test/big.jpg", big, PhotoPurpose.FEED, lowData = true, tapped = false)
        assertTrue(tap.isTap)
        assertEquals("9.0 MB", tap.sizeLabel)
        val unknown = photoLoad("https://a.test/u.jpg", emptyList(), PhotoPurpose.CHAT, lowData = true, tapped = false)
        assertEquals("https://a.test/u.jpg", unknown.model)
        assertEquals(5_000_000L, unknown.readCap)
        val tapped = photoLoad("https://a.test/big.jpg", big, PhotoPurpose.FEED, lowData = true, tapped = true)
        assertEquals("https://a.test/big.jpg", tapped.model)
        assertEquals(0L, tapped.readCap)
        assertEquals("https://a.test/p-s.jpg", photoLoad("https://a.test/p.jpg", withSmall, PhotoPurpose.FEED, true, false).model)
    }

    @Test
    fun threadThumbUsesTheSmallCopy() {
        assertEquals("https://a.test/p-s.jpg", threadThumbModel(withSmall, "https://a.test/p.jpg"))
        assertEquals("https://a.test/big.jpg", threadThumbModel(big, "https://a.test/big.jpg"))
        assertNull(photoLoad("https://a.test/big.jpg", big, PhotoPurpose.GRID, true, false).model)
    }
}
