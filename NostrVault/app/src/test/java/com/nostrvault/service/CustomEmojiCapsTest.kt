package com.nostrvault.service

import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okio.Buffer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** iOS #3847: a note draws at most 30 custom emoji, none from a file over 2 MB. */
class CustomEmojiCapsTest {
    private fun tags(n: Int) = (1..n).map { listOf("emoji", "e$it", "https://img.example.com/$it.png") }

    @Test fun atMostThirtyDrawnThePastOnesStayText() {
        val all = CustomEmoji.fromTags(tags(40))
        val drawn = CustomEmoji.drawn(all)
        assertEquals(30, drawn.size)
        assertEquals((1..30).map { "e$it" }, drawn.keys.toList())
        val segs = CustomEmoji.segments(":e30: :e31:", drawn)
        assertTrue(segs.first() is CustomEmoji.Segment.Emoji)
        assertTrue(segs.last() is CustomEmoji.Segment.Text)
        assertEquals(5, CustomEmoji.drawn(CustomEmoji.fromTags(tags(5))).size)
    }

    private val client = OkHttpClient.Builder().addInterceptor(ImageByteCap).build()

    private fun get(server: MockWebServer, cap: Long?): Pair<Int, ByteArray?> {
        val req = Request.Builder().url(server.url("/e.png")).apply { cap?.let { header(ImageByteCap.HEADER, it.toString()) } }.build()
        client.newCall(req).execute().use { r ->
            val bytes = runCatching { r.body!!.bytes() }.getOrNull()
            return r.code to bytes
        }
    }

    @Test fun anAnnouncedBigFileIsRefused() {
        MockWebServer().use { server ->
            server.enqueue(MockResponse().setBody(Buffer().write(ByteArray(3000))))
            assertEquals(413, get(server, 2000).first)
            // The header never leaves the phone.
            assertNull(server.takeRequest().getHeader(ImageByteCap.HEADER))
        }
    }

    @Test fun anUnannouncedBigFileFailsWhileRead() {
        MockWebServer().use { server ->
            server.enqueue(MockResponse().setChunkedBody(Buffer().write(ByteArray(3000)), 500))
            val (code, bytes) = get(server, 2000)
            assertEquals(200, code)
            assertNull(bytes)
        }
    }

    @Test fun aSmallFileOrNoCapLoads() {
        MockWebServer().use { server ->
            server.enqueue(MockResponse().setBody(Buffer().write(ByteArray(1000))))
            server.enqueue(MockResponse().setBody(Buffer().write(ByteArray(3000))))
            assertEquals(1000, get(server, 2000).second!!.size)
            assertEquals(3000, get(server, null).second!!.size)
        }
    }
}
