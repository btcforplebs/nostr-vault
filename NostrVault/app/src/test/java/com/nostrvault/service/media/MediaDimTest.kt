package com.nostrvault.service.media

import com.nostrvault.service.DMFile
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class MediaDimTest {
    @Test fun `a portrait clip stored on its side is HxW`() {
        assertEquals(1080 to 1920, MediaDim.turned(1920, 1080, 90))
        assertEquals(1080 to 1920, MediaDim.turned(1920, 1080, 270))
        assertEquals(1920 to 1080, MediaDim.turned(1920, 1080, 180))
        assertEquals("1080x1920", MediaDim.tag(MediaDim.turned(1920, 1080, 90)))
    }

    @Test fun `unknown size has no tag`() {
        assertNull(MediaDim.tag(MediaDim.turned(0, 1080, 90)))
    }

    @Test fun `kind 15 carries dim when known and none when not`() {
        val enc = DMFile.encrypt(ByteArray(32) { it.toByte() })
        val with = DMFile.fileMessage("https://files.example/${enc.x}", enc, "video/mp4", "1080x1920")
        assertTrue(with.tags.contains(listOf("dim", "1080x1920")))
        val without = DMFile.fileMessage("https://files.example/${enc.x}", enc, "video/mp4", null)
        assertTrue(without.tags.none { it.firstOrNull() == "dim" })
    }
}
