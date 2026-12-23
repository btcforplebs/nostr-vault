package com.nostrvault.ui.screens.compose

import okhttp3.Dns
import okhttp3.OkHttpClient
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.net.InetAddress

/** A media link pasted into the composer never sends a `.fips` name to a resolver. */
class PastedMediaUrlTest {
    private val server = MockWebServer()
    private val file = File.createTempFile("pasted", ".tmp")
    private val looked = mutableListOf<String>()
    private val client = OkHttpClient.Builder().dns(object : Dns {
        override fun lookup(hostname: String): List<InetAddress> {
            looked += hostname
            return listOf(InetAddress.getByName("127.0.0.1"))
        }
    }).build()

    @Before fun up() = server.start(InetAddress.getByName("127.0.0.1"), 0)
    @After fun down() { server.shutdown(); file.delete() }

    private fun refused(url: String) = runCatching { PastedMediaUrl.download(url, file, client) }.exceptionOrNull() is PastedMediaUrl.MeshAddress

    @Test fun aFipsLinkIsRefusedBeforeAnyLookup() {
        for (host in listOf("npub1abc.fips", "NPUB1ABC.FIPS", "site.fips.", "npub1abc%2Efips")) {
            assertTrue(host, refused("http://$host:${server.port}/a.jpg"))
        }
        assertEquals(emptyList<String>(), looked)
        assertEquals(0, server.requestCount)
    }

    @Test fun aRedirectToOneIsRefusedToo() {
        server.enqueue(MockResponse().setResponseCode(302).setHeader("Location", "http://npub1abc.fips:${server.port}/a.jpg"))
        assertTrue(refused("http://media.example:${server.port}/a.jpg"))
        assertEquals(listOf("media.example"), looked)
        assertEquals(1, server.requestCount)
    }

    @Test fun anOrdinaryLinkIsSavedThroughARedirect() {
        server.enqueue(MockResponse().setResponseCode(301).setHeader("Location", "/b.jpg"))
        server.enqueue(MockResponse().setBody("jpeg").setHeader("Content-Type", "image/jpeg"))
        assertEquals("image/jpeg", PastedMediaUrl.download("http://media.example:${server.port}/a.jpg", file, client))
        assertEquals("jpeg", file.readText())
    }

    @Test fun anErrorPageIsNotAttached() {
        server.enqueue(MockResponse().setResponseCode(404).setBody("<h1>gone</h1>"))
        assertEquals("HTTP 404", runCatching { PastedMediaUrl.download("http://media.example:${server.port}/a.jpg", file, client) }.exceptionOrNull()?.message)
    }
}
