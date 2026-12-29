package com.nostrvault.fips

import android.text.SpannedString
import androidx.compose.ui.graphics.ImageBitmap
import androidx.core.text.HtmlCompat
import com.nostrvault.fips.FipsPreviews.State
import com.nostrvault.ui.components.fetchOgMetadata
import com.nostrvault.util.UrlSafety
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.mockkStatic
import io.mockk.unmockkAll
import io.mockk.verify
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.test.runTest
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import okhttp3.mockwebserver.SocketPolicy
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/** A `.fips` link's preview through a stand-in door: only after a tap, only that site, and why there is none. */
class FipsPreviewsTest {
    private val npub = "npub1zz87rqy3g8c0tvstratmsph5jfp6ar3tpqmquynawv7du2aeq6gqr88wux"
    private val other = "npub16ahvhdh729qndxmch9qf595mxh2zjcfa9jjau2pj86p8wuwpnlps3phvau"
    private val site = "http://$npub.fips/blog"
    private lateinit var server: MockWebServer
    private val pages = HashMap<String, MockResponse>()
    private val asked = java.util.Collections.synchronizedList(ArrayList<String>())
    private val doors = java.util.Collections.synchronizedList(ArrayList<String>())
    private val picture = mockk<ImageBitmap>()
    private var decoded = 0

    @Before fun up() {
        mockkStatic(HtmlCompat::class)
        every { HtmlCompat.fromHtml(any(), any()) } answers {
            val text = firstArg<String>().replace("&#39;", "'").replace("&amp;", "&")
            mockk<SpannedString> { every { this@mockk.toString() } returns text }
        }
        server = MockWebServer().apply {
            dispatcher = object : Dispatcher() {
                override fun dispatch(request: RecordedRequest): MockResponse {
                    asked += request.path!!.removePrefix("/tok3n")
                    assertEquals("$npub.fips", request.getHeader("Host"))
                    for (h in listOf("Cookie", "Authorization", "Referer")) assertNull(h, request.getHeader(h))
                    return pages[request.path!!.removePrefix("/tok3n")] ?: MockResponse().setResponseCode(404)
                }
            }
            start()
        }
    }

    @After fun down() {
        server.shutdown()
        unmockkAll()
    }

    private fun previews(door: (String, Int) -> MeshSiteIngress = { _, _ -> MeshSiteIngress.Ready("http://127.0.0.1:${server.port}/tok3n") }) =
        FipsPreviews({ n, port -> doors += n; door(n, port) }, CoroutineScope(Dispatchers.Unconfined), { decoded++; picture }) { d, client ->
            MeshSiteFetcher(d, treeWaitMs = 100, treePollMs = 20, client = client, retryWindowMs = 100, retryPauseMs = 20)
        }

    private fun html(head: String) = MockResponse().setHeader("Content-Type", "text/html").setBody("<html><head>$head</head><body>x</body></html>")
    private fun og(name: String, value: String) = "<meta property=\"og:$name\" content=\"$value\">"
    private fun png(bytes: Int = 10) = MockResponse().setHeader("Content-Type", "image/png").setBody("p".repeat(bytes))
    private fun FipsPreviews.tap(url: String = site, picture: Boolean = true): State? { load(url, picture) { true }; return states.value[url] }

    @Test fun nothingIsAskedBeforeTheTapAndOneTapLoadsTheCardOnce() {
        pages["/blog"] = html(og("title", "Bob&#39;s blog") + og("description", "Hi") + og("site_name", "Bob") + og("image", "/cover.png"))
        pages["/cover.png"] = png()
        val p = previews()
        assertTrue(p.states.value.isEmpty())
        assertEquals(site, FipsPreviews.siteOf("$site#part"))
        assertTrue("no door opened", doors.isEmpty())
        assertEquals(0, server.requestCount)

        val got = p.tap() as State.Loaded
        assertEquals(listOf("Bob's blog", "Hi", "Bob"), listOf(got.page.title, got.page.description, got.page.siteName))
        assertSame(picture, got.picture)
        assertEquals(false, got.loadingPicture)
        assertEquals(listOf("/blog", "/cover.png"), asked)
        assertEquals("only this site's door", setOf(npub), doors.toSet())
        p.tap()
        assertEquals("kept", 2, server.requestCount)
    }

    @Test fun onlyARealNpubOnTheWebsOwnPortIsRead() {
        assertEquals("http://$npub.fips/", FipsPreviews.siteOf("https://$npub.fips"))
        assertEquals("http://$npub.fips/a?b=1", FipsPreviews.siteOf("HTTP://x@${npub.uppercase()}.FIPS:80/a?b=1"))
        val p = previews()
        val refused = listOf(
            "http://$npub.fips:8080/", "https://$npub.fips:443/", "http://site.fips/", "http://fips/", "http://a.$npub.fips/",
            // One letter off: the checksum says it is no one's key.
            "http://${npub.dropLast(1)}q.fips/", "ftp://$npub.fips/", "http://$npub.fips.example/", "https://example.com/", "http://127.0.0.1/", "",
        )
        for (url in refused) {
            assertNull(url, FipsPreviews.siteOf(url))
            p.load(url, true) { true }
        }
        assertTrue(p.states.value.isEmpty())
        assertTrue(doors.isEmpty())
    }

    @Test fun aRedirectIsFollowedOnTheSameSiteOnly() {
        pages["/blog"] = MockResponse().setResponseCode(302).setHeader("Location", "/new")
        pages["/new"] = html("<title>New</title>")
        assertEquals("New", (previews().tap() as State.Loaded).page.title)
        for (to in listOf("https://example.com/", "http://$other.fips/", "http://$npub.fips:8080/", "http://127.0.0.1:${server.port}/new", "http://site.fips/")) {
            asked.clear(); doors.clear()
            pages["/blog"] = MockResponse().setResponseCode(302).setHeader("Location", to)
            assertEquals(to, State.Nothing, previews().tap())
            assertEquals(to, listOf("/blog"), asked)
            assertEquals(to, setOf(npub), doors.toSet())
        }
    }

    @Test fun thePictureStaysOnTheSameSite() {
        for (image in listOf("https://example.com/a.png", "//example.com/a.png", "http://$other.fips/a.png", "http://$npub.fips:81/a.png", "http://127.0.0.1/a.png", "data:image/png;base64,AA", "http://site.fips/a.png")) {
            asked.clear(); doors.clear()
            pages["/blog"] = html(og("title", "T") + og("image", image))
            val got = previews().tap() as State.Loaded
            assertNull(image, got.picture)
            assertEquals(image, listOf("/blog"), asked)
            assertEquals(image, setOf(npub), doors.toSet())
            // With no words either, there is nothing to show.
            pages["/blog"] = html(og("image", image))
            assertEquals(image, State.Nothing, previews().tap())
        }
        pages["/blog"] = html(og("title", "T") + og("image", "https://$npub.fips/a.png"))
        pages["/a.png"] = MockResponse().setResponseCode(302).setHeader("Location", "https://example.com/b.png")
        assertNull("its redirect too", (previews().tap() as State.Loaded).picture)
        pages["/a.png"] = png()
        assertSame(picture, (previews().tap() as State.Loaded).picture)
    }

    @Test fun aPictureTooBigOrNoPictureIsLeftOut() {
        pages["/blog"] = html(og("title", "T") + og("image", "/a.png"))
        for (bad in listOf(png(FipsPreviews.MAX_PICTURE_BYTES + 1), html(""), MockResponse().setResponseCode(500).setHeader("Content-Type", "image/png"))) {
            pages["/a.png"] = bad
            val got = previews().tap() as State.Loaded
            assertEquals("T", got.page.title)
            assertNull(got.picture)
        }
        assertEquals("never handed to the decoder", 0, decoded)
        pages["/a.png"] = png(FipsPreviews.MAX_PICTURE_BYTES)
        assertSame(picture, (previews().tap() as State.Loaded).picture)
        asked.clear()
        assertNull("Low data", (previews().tap(picture = false) as State.Loaded).picture)
        assertEquals(listOf("/blog"), asked)
    }

    @Test fun onlyThePagesStartIsRead() {
        pages["/blog"] = MockResponse().setHeader("Content-Type", "text/html").setBody("<head>" + " ".repeat(40_000) + "<title>Late</title></head>")
        assertEquals(State.Nothing, previews().tap())
    }

    @Test fun aSiteWithNothingToShowAndOneOutOfReachAreToldApartAndCanBeTriedAgain() {
        val p = previews()
        assertEquals("a 404", State.Nothing, p.tap())
        pages["/blog"] = html("<title>404 Not Found</title>").setResponseCode(404)
        assertEquals("a 404's own title is not the page's", State.Nothing, p.tap())
        pages["/blog"] = html("")
        assertEquals("no tags", State.Nothing, p.tap())
        pages["/blog"] = MockResponse().setSocketPolicy(SocketPolicy.DISCONNECT_AFTER_REQUEST)
        assertEquals(State.Unreached, p.tap())
        pages["/blog"] = html("<title>Back</title>")
        assertEquals("Back", (p.tap() as State.Loaded).page.title)
        for (none in listOf(MeshSiteIngress.EngineOff, MeshSiteIngress.NoSeeds, MeshSiteIngress.NotReady, MeshSiteIngress.Failed)) {
            assertEquals("$none", State.Unreached, previews { _, _ -> none }.tap())
        }
    }

    @Test fun theMeshSwitchOffIsSaidAndTryingAgainAsksAgain() {
        pages["/blog"] = html("<title>T</title>")
        var on = false
        val p = previews { _, _ -> if (on) MeshSiteIngress.Ready("http://127.0.0.1:${server.port}/tok3n") else MeshSiteIngress.MeshOff }
        assertEquals(State.MeshOff, p.tap())
        assertEquals(0, server.requestCount)
        on = true
        assertEquals("T", (p.tap() as State.Loaded).page.title)
    }

    @Test fun previewsTurnedOffAskNothingAndStopALoadOnItsWay() {
        pages["/blog"] = html(og("title", "T") + og("image", "/a.png"))
        pages["/a.png"] = png()
        val p = previews()
        p.load(site, true) { false }
        assertTrue(doors.isEmpty() && p.states.value.isEmpty())
        // Off while the door is being opened: the page is never asked for.
        var allowed = true
        val q = previews { _, _ -> allowed = false; MeshSiteIngress.Ready("http://127.0.0.1:${server.port}/tok3n") }
        q.load(site, true) { allowed }
        assertEquals(0, server.requestCount)
        assertNull("the card waits for a tap again", q.states.value[site])
        // Off while the mesh is still finding its way: no door is asked for again.
        doors.clear(); allowed = true
        val waiting = previews { _, _ -> allowed = false; MeshSiteIngress.NotReady }
        waiting.load(site, true) { allowed }
        assertEquals(1, doors.size)
        // Off once the page is in: its picture is not.
        p.load(site, true) { asked.isEmpty() }
        assertEquals(listOf("/blog"), asked)
        assertEquals("T", (p.states.value[site] as State.Loaded).page.title)
    }

    @Test fun onlySoManyPreviewsAreKept() {
        val p = previews()
        repeat(FipsPreviews.KEPT + 20) { p.tap("http://$npub.fips/$it") }
        assertEquals(FipsPreviews.KEPT, p.states.value.size)
        assertNull(p.states.value["http://$npub.fips/0"])
    }

    /** The guard for web links looks a name up to check it: a mesh name must not get that far. */
    @Test fun aWebPreviewNeverLooksAMeshNameUp() = runTest {
        mockkObject(UrlSafety)
        for (url in listOf(site, "https://$npub.fips/", "http://site.fips:8080/x")) assertNull(fetchOgMetadata(url).title)
        verify(exactly = 0) { UrlSafety.isSafeRemoteUrl(any()) }
    }
}
