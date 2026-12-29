package com.nostrvault.ui.screens

import kotlinx.serialization.json.Json
import okhttp3.OkHttpClient
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Media names the server that didn't answer, and doesn't nag about one that simply lists nothing. */
class MediaServerListsTest {
    private fun ask(response: MockResponse): MediaServerList = MockWebServer().use { server ->
        server.enqueue(response)
        server.start()
        MediaServerList.ask(OkHttpClient(), Json { ignoreUnknownKeys = true }, server.url("/").toString().trimEnd('/'), "ab")
    }

    @Test fun `a list is a list, even an empty one`() {
        assertEquals(MediaServerList.Files(emptyList()), ask(MockResponse().setBody("[]")))
        val got = ask(MockResponse().setBody("""[{"url":"https://a.example/x","sha256":"x"}]"""))
        assertEquals("x", (got as MediaServerList.Files).blobs.single().sha256)
    }

    @Test fun `an error on its side or a page instead of a list is no answer`() {
        for (code in listOf(500, 502, 503, 429)) assertEquals(MediaServerList.NoAnswer, ask(MockResponse().setResponseCode(code)))
        assertEquals(MediaServerList.NoAnswer, ask(MockResponse().setBody("<html>sign in</html>")))
    }

    @Test fun `a server with no list to give did answer`() {
        for (code in listOf(401, 403, 404)) assertEquals(MediaServerList.NotOffered, ask(MockResponse().setResponseCode(code)))
    }

    @Test fun `a server that is off is no answer`() {
        val gone = MockWebServer().apply { start() }.let { s -> s.url("/").toString().trimEnd('/').also { s.shutdown() } }
        assertEquals(MediaServerList.NoAnswer, MediaServerList.ask(OkHttpClient(), Json, gone, "ab"))
    }

    @Test fun `the line names them`() {
        assertNull(serversNotAnsweringLine(emptyList()))
        assertTrue(serversNotAnsweringLine(listOf("https://a.example"))!!.startsWith("a.example didn't answer."))
        assertTrue(serversNotAnsweringLine(listOf("https://a.example", "https://b.example"))!!.startsWith("a.example and b.example didn't"))
        assertTrue(serversNotAnsweringLine(listOf("https://a.x", "https://b.x", "https://c.x", "https://d.x"))!!.startsWith("a.x, b.x and 2 more didn't"))
    }
}
