package com.nostrvault.fips

import com.nostrvault.fips.FipsUrl.Navigation
import com.nostrvault.fips.FipsUrl.Request
import com.nostrvault.fips.FipsUrl.Route
import com.nostrvault.ui.components.PreviewDns
import com.nostrvault.ui.components.fetchOgMetadata
import com.nostrvault.util.UrlSafety
import io.mockk.mockkObject
import io.mockk.unmockkObject
import io.mockk.verify
import kotlinx.coroutines.test.runTest
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.URLEncoder
import java.net.UnknownHostException

/**
 * A link that names a `.fips` host opens over the mesh or is refused, whatever else is in it. A WebView leaves characters
 * such as `|` in a URL that `java.net.URI` refuses, and such a link once read as an ordinary web page.
 */
class FipsLinkCharactersTest {
    // A random string in the npub charset, not a real account.
    private val npub = "npub1z2g42utgkc5tv49xgwy7lplfd8048vuwv9krcc23m828kdjm3cl68tgcyy"
    private val odd = listOf("|", "{", "}", "{1}", "^", "`", "\"", "<", ">", "[", "]", "%", "%zz", "a|b{c}^`[d]%", "é", "漢")
    /** Each odd character in the path, the query and the fragment. */
    private val rests = odd.flatMap { listOf("/a${it}b", "/?q=${it}", "/#${it}", "/p$it?q=$it#$it") }

    @Test fun tappedAndTypedLinksOpenOverTheMesh() {
        for (rest in rests) {
            val site = "http://$npub.fips$rest"
            for (inApp in listOf(true, false)) {
                assertEquals(Route.Mesh(site), FipsUrl.route(site, inApp))
                assertEquals(Route.Mesh(site), FipsUrl.route("https://$npub.fips$rest", inApp))
                assertEquals(Route.Mesh("http://$npub.fips:8080$rest"), FipsUrl.route("http://me:pw@$npub.fips:8080$rest", inApp))
                assertEquals("not an npub", Route.RefusedFips, FipsUrl.route("http://site.fips$rest", inApp))
            }
            for (typed in listOf("$npub.fips$rest", site)) assertEquals(typed, Route.Mesh(site), FipsUrl.route(FipsUrl.typedUrl(typed)!!, inApp = true))
        }
        assertEquals("no slash before the query", Route.Mesh("http://$npub.fips/?a|b"), FipsUrl.route(FipsUrl.typedUrl("$npub.fips?a|b")!!, inApp = true))
        assertEquals(Route.Mesh("http://$npub.fips/a%20b"), FipsUrl.route("http://$npub.fips/a b", inApp = true))
    }

    @Test fun pagesAndTheirRequestsNeverPassAFipsHost() {
        for (rest in rests) {
            val site = "http://$npub.fips$rest"
            for (fromMesh in listOf(true, false)) {
                assertEquals(Navigation.Allow, FipsUrl.navigation(site, isMainFrame = true, fromMesh = fromMesh))
                assertEquals(Navigation.Load(site), FipsUrl.navigation("https://$npub.fips$rest", isMainFrame = true, fromMesh = fromMesh))
                assertEquals(Navigation.Refuse, FipsUrl.navigation(site, isMainFrame = false, fromMesh = fromMesh))
                assertEquals(Navigation.Refuse, FipsUrl.navigation("ws://$npub.fips$rest", isMainFrame = true, fromMesh = fromMesh))
                assertEquals(Navigation.Refuse, FipsUrl.navigation("http://site.fips$rest", isMainFrame = true, fromMesh = fromMesh))
            }
            val leave = "nvleave:" + URLEncoder.encode(site, "UTF-8").replace("+", "%20")
            assertEquals(Navigation.Load(site), FipsUrl.navigation(leave, isMainFrame = true, fromMesh = true))
            for (allowed in listOf(true, false)) {
                assertEquals(Request.Mesh(npub, site), FipsUrl.request(site, isMainFrame = true, meshPage = null, allowedTopLevel = allowed))
                assertEquals(Request.Block, FipsUrl.request("http://site.fips$rest", isMainFrame = true, meshPage = null, allowedTopLevel = allowed))
            }
            assertEquals("a web page's picture", Request.Block, FipsUrl.request(site, isMainFrame = false, meshPage = null, allowedTopLevel = false))
            assertEquals("the page's own", Request.Mesh(npub, site), FipsUrl.request(site, isMainFrame = false, meshPage = "http://$npub.fips/", allowedTopLevel = false))
            assertTrue(FipsUrl.sameSite(site, "http://$npub.fips/"))
        }
    }

    @Test fun redirectsToAFipsHostStayOnTheMesh() {
        val page = "http://$npub.fips/old/page?x=1|2"
        for (rest in rests) {
            val site = FipsUrl.redirectTarget("https://$npub.fips$rest", page)
            assertEquals(rest, npub, FipsUrl.meshNpub(site))
            assertTrue(rest, FipsUrl.sameSite(site, FipsUrl.redirectTarget(rest, page)))
            assertNull(rest, FipsUrl.redirectTarget("http://site.fips$rest", page))
        }
        assertEquals("http://$npub.fips/old/next?a|b", FipsUrl.redirectTarget("next?a|b", page))
        assertEquals("https://example.com/a?b|c", FipsUrl.redirectTarget("https://example.com/a?b|c", page))
    }

    /** The door itself: a subresource's redirect with such characters is followed on the mesh. */
    @Test fun theFetcherFollowsSuchARedirect() {
        val door = MockWebServer().apply {
            enqueue(MockResponse().setResponseCode(302).setHeader("Location", "http://$npub.fips/b?c|d"))
            enqueue(MockResponse().setHeader("Content-Type", "text/plain").setBody("ok"))
            start()
        }
        try {
            val fetcher = MeshSiteFetcher({ _, _ -> MeshSiteIngress.Ready("http://127.0.0.1:${door.port}/tok") })
            val reply = fetcher.fetch(npub, "http://$npub.fips/a?x|{y}", "GET", isMain = false) as MeshSiteFetcher.Reply.Body
            assertEquals("ok", reply.stream.reader().readText())
            assertEquals("/tok/a?x|{y}", door.takeRequest().path)
            assertEquals("/tok/b?c|d", door.takeRequest().path)
        } finally {
            door.shutdown()
        }
    }

    @Test fun everySpellingABrowserReadsAsFipsIsFips() {
        for (url in listOf(
            "http:$npub.fips/", "http:/$npub.fips/", "http:///$npub.fips/", "http:\\\\$npub.fips\\", "HTTP://${npub.uppercase()}.FIPS/",
            "http://$npub.fips\\@example.com/", "http://example.com@$npub.fips/", "http://a@b@$npub.fips/", " http://$npub.fips/ ",
            "http://$npub%2Efips/", "http://$npub.%66ips/", "http://$npub\u3002fips/", "http://$npub.\uFF46\uFF49\uFF50\uFF53/",
            "ht\ntp://$npub.fi\tps/", "http://$npub.fi\u00ADps/", "http://$npub.fips./", "http://$npub.fips:/", "http://$npub.fips:0080/",
        )) {
            assertEquals(url, npub, FipsUrl.meshNpub(url))
            assertTrue(url, FipsUrl.route(url, inApp = false) is Route.Mesh)
        }
        for (url in listOf(
            "http://$npub.fips:0/", "http://$npub.fips:99999/", "http://$npub.fips:x|y/", "http://$npub.fips:-1/", "http://$npub.fips%2Fa/",
            "http://site.fips/", "http://%zz.fips/", "http://|.fips/", "http://a b.fips/", "http://$npub.fips../", "https://fips/",
        )) {
            assertEquals(url, Route.RefusedFips, FipsUrl.route(url, inApp = false))
            assertEquals(url, Navigation.Refuse, FipsUrl.navigation(url, isMainFrame = true, fromMesh = false))
            assertEquals(url, Request.Block, FipsUrl.request(url, isMainFrame = true, meshPage = null, allowedTopLevel = true))
        }
    }

    @Test fun normalWebsitesWithTheSameCharactersStillOpen() {
        val hosts = listOf("example.com", "example.com:8443", "my_host.example", "[::1]:3000", "bücher.example", "fips.example")
        for (host in hosts) for (rest in rests) {
            val url = "https://$host$rest"
            assertEquals(Route.Web(url), FipsUrl.route(url, inApp = true))
            assertEquals(Route.System, FipsUrl.route(url, inApp = false))
            assertEquals(Navigation.Allow, FipsUrl.navigation(url, isMainFrame = true, fromMesh = false))
            assertEquals(Navigation.LeaveMesh(url), FipsUrl.navigation(url, isMainFrame = true, fromMesh = true))
            assertEquals(Request.Pass, FipsUrl.request(url, isMainFrame = false, meshPage = null, allowedTopLevel = false))
            assertEquals(url, FipsUrl.typedUrl(url))
        }
        for (url in listOf("https://example.com/$npub.fips?a|b", "https://example.com/?u=http://$npub.fips/", "https://example.com\\@$npub.fips/",
            "https://example.com#@$npub.fips/", "https://$npub.fips@example.com/")) {
            assertEquals("only the host counts", Route.Web(url), FipsUrl.route(url, inApp = true))
        }
        assertEquals("example.com", FipsUrl.hostOf("https://example.com:8443/a|b"))
        assertEquals("[::1]", FipsUrl.hostOf("http://[::1]:3000/{x}"))
        for (none in listOf("", "|", "mailto:a@site.example", "data:text/html,|", "about:blank", "http://", "http://[::1", "https://]")) FipsUrl.hostOf(none)
        assertNull(FipsUrl.hostOf("mailto:a@$npub.fips"))
        assertFalse(FipsUrl.isFipsHost(FipsUrl.hostOf("https://example.com/")))
    }

    /** A link's card in a post: the check for web links looks the name up, so a mesh name stops before it. */
    @Test fun aLinkCardNeverLooksAMeshNameUp() = runTest {
        mockkObject(UrlSafety)
        try {
            for (rest in rests + "/") for (host in listOf("$npub.fips", "site.fips", "$npub.fips:8080"))
                assertNull(fetchOgMetadata("https://$host$rest").title)
            verify(exactly = 0) { UrlSafety.isSafeRemoteUrl(any()) }
        } finally {
            unmockkObject(UrlSafety)
        }
        for (name in listOf("$npub.fips", "site.fips", "SITE.FIPS."))
            assertTrue(name, assertThrows(UnknownHostException::class.java) { PreviewDns.lookup(name) }.message!!.contains("mesh name"))
    }
}
