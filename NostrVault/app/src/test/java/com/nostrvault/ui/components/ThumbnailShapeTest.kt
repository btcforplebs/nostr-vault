package com.nostrvault.ui.components

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Before
import org.junit.Test

/** A line's thumbnail tells the post it opens into how tall its photo is. */
class ThumbnailShapeTest {
    private val url = "https://example.com/photo.jpg"

    @Before fun reset() = MediaAspectCache.clear()

    @Test fun `a photo with no known size gets its shape from the thumbnail`() {
        assertNull(knownAspectRatio(emptyList(), url))
        rememberThumbnailShape(url, shown = url, 160, 80)
        assertEquals(2f, knownAspectRatio(emptyList(), url)!!, 0.001f)
    }

    @Test fun `until the thumbnail has loaded the size stays unknown`() {
        rememberThumbnailShape(url, shown = url, 0, 0)
        rememberThumbnailShape(url, shown = url, -1, 80)
        assertNull(knownAspectRatio(emptyList(), url))
    }

    @Test fun `the photo's own shape beats the size the author gave`() {
        val tags = listOf(listOf("imeta", "url $url", "dim 300x600"))
        assertEquals(0.5f, knownAspectRatio(tags, url)!!, 0.001f)
        rememberThumbnailShape(url, shown = url, 160, 160)
        assertEquals(1f, knownAspectRatio(tags, url)!!, 0.001f)
    }

    @Test fun `a small copy or a video's poster may be cut, so neither counts`() {
        rememberThumbnailShape(url, shown = "https://example.com/small.jpg", 100, 100)
        assertNull(knownAspectRatio(emptyList(), url))
        val clip = "https://example.com/clip.mp4"
        rememberThumbnailShape(clip, shown = clip, 160, 90)
        assertNull(knownAspectRatio(emptyList(), clip))
    }
}
