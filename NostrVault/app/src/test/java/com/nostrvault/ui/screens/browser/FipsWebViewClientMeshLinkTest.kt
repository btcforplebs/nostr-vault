package com.nostrvault.ui.screens.browser

import android.net.Uri
import android.webkit.WebResourceRequest
import android.webkit.WebView
import com.nostrvault.fips.MeshSiteFetcher
import io.mockk.Runs
import io.mockk.every
import io.mockk.just
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.unmockkObject
import io.mockk.verify
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/** A page's link to a `.fips` site asks first, whichever way the page writes it. */
class FipsWebViewClientMeshLinkTest {
    private val npub = "npub1z2g42utgkc5tv49xgwy7lplfd8048vuwv9krcc23m828kdjm3cl68tgcyy"
    private val site = "http://$npub.fips/a"
    private val web = "https://example.com/"
    private val asked = mutableListOf<String>()
    private val view = mockk<WebView>(relaxed = true)
    private var own = emptySet<String>()
    private val toType = mutableListOf<String>()
    private val touch = BrowserTouch { false }
    private var now = 0L
    private val fetcher = mockk<MeshSiteFetcher>(relaxed = true) {
        every { fetch(any(), any(), any(), any(), any(), any()) } answers { fetched += secondArg<String>(); MeshSiteFetcher.Reply.Page("site") }
    }
    private val fetched = mutableListOf<String>()
    private val client = FipsWebViewClient(fetcher, guardInstalled = true, ownDevices = { own }, takeTouch = touch::take, clock = { now })
        .apply { onOpenMesh = { asked += it }; onMustType = { toType += it } }

    @Before fun up() { mockkObject(MeshProxy); every { MeshProxy.set(any(), any(), any()) } just Runs }

    @After fun down() = unmockkObject(MeshProxy)

    private fun show(url: String) {
        every { view.url } returns url
        client.doUpdateVisitedHistory(view, url, false)
    }

    private fun follow(url: String, gesture: Boolean = true, main: Boolean = true, touched: Boolean = gesture, redirect: Boolean = false): Boolean {
        if (touched) touch.note()
        val uri = mockk<Uri> { every { this@mockk.toString() } returns url }
        return client.shouldOverrideUrlLoading(view, mockk<WebResourceRequest>(relaxed = true) {
            every { this@mockk.url } returns uri
            every { isForMainFrame } returns main
            every { hasGesture() } returns gesture
            every { isRedirect } returns redirect
        })
    }

    @Test fun aWebPagesTappedLinkAsks() {
        show(web)
        assertTrue(follow(site))
        assertEquals(listOf(site), asked)
        verify(exactly = 0) { view.loadUrl(any()) }
    }

    @Test fun everySpellingOfTheLinkAsks() {
        show(web)
        for (link in listOf("nvleave:http%3A%2F%2F$npub.fips%2Fa", "https://$npub.fips/a", "x-safari-$site", "x-safari-https://$npub.fips/a")) {
            asked.clear()
            assertTrue(link, follow(link))
            assertEquals(link, listOf(site), asked)
        }
        verify(exactly = 0) { view.loadUrl(any()) }
    }

    @Test fun anEncodedDotReadsAsThePlainSpelling() {
        show(web)
        follow("x-safari-https://$npub%2Efips/a%2Eb?c")
        own = setOf(npub)
        follow("x-safari-http://$npub%2Efips:8080/a")
        assertEquals(listOf("http://$npub.fips/a%2Eb?c"), asked)
        assertEquals(listOf("http://$npub.fips:8080/a"), toType)
        verify(exactly = 0) { view.loadUrl(any()) }
    }

    @Test fun aScriptOpensNothingAndAsksNothing() {
        show(web)
        for (link in listOf(site, "nvleave:http%3A%2F%2F$npub.fips%2Fa", "x-safari-$site")) assertTrue(link, follow(link, gesture = false))
        assertTrue(asked.isEmpty())
        verify(exactly = 0) { view.loadUrl(any()) }
    }

    @Test fun aSitesOwnLinksJustOpenButNotItsOtherPorts() {
        show(site)
        assertFalse(follow("http://$npub.fips/b", gesture = false))
        assertTrue(asked.isEmpty())
        assertTrue(follow("http://$npub.fips:8080/"))
        assertEquals(listOf("http://$npub.fips:8080/"), asked)
    }

    @Test fun anotherPortOfYourOwnDeviceSaysToTypeItInEverySpelling() {
        own = setOf(npub)
        val port = "http://$npub.fips:8080/a"
        for (from in listOf(web, site)) {
            show(from)
            for (link in listOf(port, "nvleave:http%3A%2F%2F$npub.fips%3A8080%2Fa", "x-safari-$port")) {
                toType.clear()
                assertTrue(link, follow(link, gesture = false))
                assertTrue(toType.isEmpty())
                assertTrue(link, follow(link))
                assertEquals(link, listOf(port), toType)
            }
        }
        assertTrue(asked.isEmpty())
        verify(exactly = 0) { view.loadUrl(any()) }
    }

    /** WebView never asks shouldInterceptRequest about where a redirect goes: only a fresh load reaches the mesh. */
    @Test fun aRedirectToAMeshSiteIsLoadedAfreshOrNotAtAll() {
        show(site)
        assertTrue("back to the site on screen", follow("http://$npub.fips/{1}?a|b", gesture = false, redirect = true))
        verify(exactly = 1) { view.loadUrl("http://$npub.fips/{1}?a|b") }
        show(web)
        assertTrue(follow(site, gesture = false, redirect = true))
        assertTrue(asked.isEmpty())
        assertTrue(follow(site, redirect = true))
        assertEquals("a tapped link that ends there asks", listOf(site), asked)
        assertFalse(follow("https://example.org/?a|b", redirect = true))
        verify(exactly = 1) { view.loadUrl(any()) }
    }

    @Test fun oneTouchAsksOnce() {
        show(web)
        assertTrue(follow(site))
        // WebView still calls it a gesture for a few seconds.
        assertTrue(follow("http://$npub.fips/b", touched = false))
        assertEquals(listOf(site), asked)
        assertTrue(follow("http://$npub.fips/c"))
        assertEquals(2, asked.size)
    }

    /** A top-level load as WebView makes it, one the page's script or the reader started. Then the page shows. */
    private fun load(url: String) {
        val uri = mockk<Uri> { every { this@mockk.toString() } returns url }
        client.shouldInterceptRequest(view, mockk<WebResourceRequest>(relaxed = true) {
            every { this@mockk.url } returns uri
            every { isForMainFrame } returns true
            every { method } returns "GET"
        })
        show(url)
    }

    @Test fun aScriptsBackToAMeshSiteAsksItNothing() {
        val port = "http://$npub.fips:8080/a"
        for (back in listOf(site, port)) {
            client.allowMesh(back); load(back)
            assertEquals("the reader's own", listOf(back), fetched)
            show(web)
            load(back)
            assertEquals("the page's history.back()", listOf(back), fetched)
            // What shows is ours: it isn't the site, so its link asks, and a reload asks nothing.
            assertTrue(follow(back, gesture = false))
            load(back)
            assertEquals(listOf(back), fetched)
            client.allowMesh(back); load(back)
            assertEquals("the reader's own Back", listOf(back, back), fetched)
            load(back)
            assertEquals("reload, or a move inside the site", 3, fetched.size)
            fetched.clear()
        }
    }

    @Test fun leaveToLoadIsForOneSiteOnceAndNotForLater() {
        show(web)
        client.allowMesh(site)
        load("http://$npub.fips:8080/")
        assertTrue(fetched.isEmpty())
        show(web); now = 11_000
        load(site)
        assertTrue("too late", fetched.isEmpty())
        client.allowMesh(site)
        // Shown from a cache: no request came for it.
        show(site); show(web)
        load(site)
        assertTrue(fetched.isEmpty())
        client.allowMesh(site); client.allowMesh(web); show(web)
        load(site)
        assertTrue("then the reader went elsewhere", fetched.isEmpty())
    }

    @Test fun aWrappedFipsLinkNeverLeavesForAnotherBrowser() {
        val out = mutableListOf<String>()
        client.onExternal = { out += it }
        show(web)
        for (link in listOf(site, "http://site.fips/", "http://$npub.fips:0/", "https://site%2Efips/", "http://site%2efip%73:80/",
            "http://site\u3002fips/", "http://me@$npub%2Efips/", "https://redirect.x.com/?url=http%3A%2F%2Fsite%252Efips%2F")) repeat(3) { assertTrue(follow("x-safari-$link", gesture = false)) }
        assertTrue(out.isEmpty())
        repeat(2) { follow("x-safari-https://example.org/") }
        assertEquals(listOf("https://example.org/"), out)
    }

    @Test fun theOldPageIsJudgedWhileTheNextOneLoads() {
        show(web)
        // WebView already names the page that is loading.
        every { view.url } returns site
        assertTrue(follow(site, gesture = false))
    }

    @Test fun webLinksAreUntouched() {
        show(web)
        assertFalse(follow("https://example.org/"))
        assertTrue(asked.isEmpty())
    }
}
