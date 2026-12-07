package com.nostrvault.util

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class YouTubeLinkTest {
    private val id = "dQw4w9WgXcQ"

    @Test
    fun `reads the video id from every accepted host and path`() {
        listOf(
            "https://www.youtube.com/watch?v=$id",
            "https://youtube.com/watch?v=$id&t=42s",
            "https://m.youtube.com/watch?feature=share&v=$id",
            "https://music.youtube.com/watch?v=$id&list=RDAMVM",
            "https://youtu.be/$id",
            "https://youtu.be/$id?si=abc",
            "https://www.youtube.com/shorts/$id",
            "https://www.youtube.com/live/$id?feature=shared",
            "https://www.youtube.com/embed/$id",
            "https://www.youtube-nocookie.com/embed/$id",
            "http://www.youtube.com/watch?v=$id",
            "HTTPS://WWW.YOUTUBE.COM/watch?v=$id",
        ).forEach { assertEquals(it, id, YouTubeLink.videoId(it)) }
    }

    @Test
    fun `refuses links that are not a single video`() {
        listOf(
            "https://www.youtube.com/",
            "https://www.youtube.com/@channel",
            "https://www.youtube.com/playlist?list=PL123",
            "https://www.youtube.com/watch?v=short",
            "https://www.youtube.com/watch?v=${id}x",
            "https://www.youtube.com/watch?vv=$id",
            "https://youtu.be/",
            "https://notyoutube.com/watch?v=$id",
            "https://youtube.com.evil.example/watch?v=$id",
            "https://www.youtube.com/shorts/bad/id",
            "ftp://www.youtube.com/watch?v=$id",
            "not a url",
        ).forEach { assertNull(it, YouTubeLink.videoId(it)) }
    }

    @Test
    fun `shorts label only on shorts links`() {
        assertTrue(YouTubeLink.isShorts("https://youtube.com/shorts/$id"))
        assertFalse(YouTubeLink.isShorts("https://youtube.com/watch?v=$id"))
        assertFalse(YouTubeLink.isShorts("https://youtube.com/shorts/nope"))
    }

    @Test
    fun `thumbnail and oembed urls are built from the id`() {
        assertEquals("https://i.ytimg.com/vi/$id/hqdefault.jpg", YouTubeLink.thumbnailUrl(id))
        assertEquals(
            "https://www.youtube.com/oembed?url=https%3A%2F%2Fwww.youtube.com%2Fwatch%3Fv%3D$id&format=json",
            YouTubeLink.oembedUrl(id),
        )
        assertTrue(UrlSafety.isSafeRemoteUrl(YouTubeLink.oembedUrl(id)))
    }

    @Test
    fun `parses title and channel from oembed`() {
        val body = """{"title":"Never Gonna Give You Up","author_name":"Rick Astley","type":"video","thumbnail_url":"x"}"""
        assertEquals(YouTubeLink.Oembed("Never Gonna Give You Up", "Rick Astley"), YouTubeLink.parseOembed(body))
        assertEquals(YouTubeLink.Oembed(null, null), YouTubeLink.parseOembed("""{"title":"  "}"""))
        assertNull(YouTubeLink.parseOembed("Not Found"))
        assertNull(YouTubeLink.parseOembed("[1,2]"))
    }
}
