package com.nostrvault.service

import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okio.Buffer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test

class PhotoReadCapTest {
    private val server = MockWebServer()
    private val client = OkHttpClient.Builder().addInterceptor(PhotoReadCap).build()

    @Before fun start() = server.start()
    @After fun stop() = server.shutdown()

    private fun get(cap: Long?) = client.newCall(
        Request.Builder().url(server.url("/p.jpg")).apply { if (cap != null) header(PhotoReadCap.HEADER, "$cap") }.build(),
    ).execute()

    @Test
    fun underTheCapReadsAndTheHeaderNeverLeaves() {
        server.enqueue(MockResponse().setBody(Buffer().write(ByteArray(1000))))
        get(5000).use { assertEquals(1000, it.body!!.bytes().size) }
        assertNull(server.takeRequest().getHeader(PhotoReadCap.HEADER))
    }

    @Test
    fun aKnownLengthOverTheCapFailsWithItsSize() {
        server.enqueue(MockResponse().setBody(Buffer().write(ByteArray(6000))))
        try {
            get(5000).close()
            fail("read a photo over the cap")
        } catch (e: PhotoReadCap.PhotoOverCap) {
            assertEquals(6000L, e.bytes)
        }
    }

    @Test
    fun anUnknownLengthStopsAtTheCap() {
        server.enqueue(MockResponse().setChunkedBody(Buffer().write(ByteArray(20_000)), 1024))
        try {
            get(5000).use { it.body!!.bytes() }
            fail("read a chunked photo past the cap")
        } catch (e: PhotoReadCap.PhotoOverCap) {
            assertNull(e.bytes)
        }
    }

    @Test
    fun noHeaderNoCap() {
        server.enqueue(MockResponse().setBody(Buffer().write(ByteArray(20_000))))
        get(null).use { assertTrue(it.body!!.bytes().size == 20_000) }
    }
}
