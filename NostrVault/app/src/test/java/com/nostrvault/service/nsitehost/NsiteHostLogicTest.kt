package com.nostrvault.service.nsitehost

import com.nostrvault.service.nsitehost.NsiteHostLogic.Route
import java.time.ZoneOffset
import java.util.Locale
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The rules and words of hosting a site, as the iPhone's `NsiteHostLogicTests` and `NsiteManifestTests`. */
class NsiteHostLogicTest {
    @Test
    fun `the link is http on the node's key`() {
        assertEquals("http://npub1abc0def9xyz.fips:8080/", NsiteHostLogic.link("npub1abc0def9xyz", 8080))
        assertEquals("http://npub1abc0def9xyz.fips:12001/", NsiteHostLogic.link("npub1abc0def9xyz", 12001))
        assertNull(NsiteHostLogic.link("nsec1abc0def9xyz", 8080))
        assertNull(NsiteHostLogic.link("npub1abc/../x", 8080))
        assertNull(NsiteHostLogic.link("", 8080))
    }

    @Test
    fun `only a remote signer's account may host`() {
        assertTrue(NsiteHostLogic.mayHost("nip46"))
        for (mode in listOf("local", "", "nsec", "NIP46", "amber")) assertFalse(mode, NsiteHostLogic.mayHost(mode))
        assertEquals("To host a site, sign in with a remote signer.", NsiteHostLogic.NEEDS_REMOTE_SIGNER)
    }

    @Test
    fun `paths follow the gateway rules and refuse escapes`() {
        fun c(t: String) = NsiteHostLogic.candidates(t)
        assertEquals(listOf("/index.html"), c("/"))
        assertEquals(listOf("/index.html"), c("/?q=1"))
        assertEquals(listOf("/docs/index.html"), c("/docs/"))
        assertEquals(listOf("/about", "/about/index.html", "/about.html"), c("/about"))
        assertEquals(listOf("/diagrams/a b.svg"), c("/diagrams/a%20b.svg"))
        assertEquals(listOf("/é.svg"), c("/%C3%A9.svg"))
        assertEquals(listOf("/a+b.svg"), c("/a+b.svg"))
        for (bad in listOf("/../etc/passwd", "/%2e%2e/x", "/a/%2E%2E%2Fb", "/a%5C..%5Cb", "/a%00", "/%zz", "/%4", "/%ff", "http://evil/", "", "*")) {
            assertEquals(bad, emptyList<String>(), c(bad))
        }
    }

    @Test
    fun `a request goes through the manifest, with the site's own 404 page`() {
        val m = mapOf("/index.html" to SHA_A, "/404.html" to SHA_B)
        fun route(head: String, paths: Map<String, String> = m) = NsiteHostLogic.route(head, paths)
        val html = "text/html; charset=utf-8"
        assertEquals(Route.Blob(SHA_A, 200, html, true), route("GET / HTTP/1.1\r\nHost: x"))
        assertEquals(Route.Blob(SHA_A, 200, html, false), route("HEAD / HTTP/1.1"))
        assertEquals(Route.Blob(SHA_B, 404, html, true), route("GET /nope HTTP/1.1"))
        assertEquals(Route.Blob(SHA_B, 404, html, true), route("GET /../x HTTP/1.1"))
        assertEquals(404, (route("GET /nope HTTP/1.1", mapOf("/index.html" to SHA_A)) as Route.Plain).status)
        assertEquals(405, (route("POST / HTTP/1.1") as Route.Plain).status)
        for (bad in listOf("garbage", "", "GET /", "GET / x HTTP/1.1", "GET / FTP/1.1")) assertEquals(bad, 400, (route(bad) as Route.Plain).status)
        // A hash is not a way in: only the manifest's paths are.
        assertEquals(404, (route("GET /$SHA_A HTTP/1.1") as Route.Blob).status)
    }

    @Test
    fun `only a well formed manifest is a site`() {
        val path = listOf("path", "/index.html", SHA_A)
        fun m(kind: Int, vararg tags: List<String>) = NsiteHostLogic.manifest("x", kind, 1, tags.toList())
        assertNull("named without d", m(35128, path))
        assertNull("root with d", m(15128, listOf("d", "a"), path))
        assertNull(m(1, path))
        assertNull("no files", m(15128))
        assertNull("no real files", m(15128, listOf("path", "index.html", SHA_A), listOf("path", "/x", "../../etc"), listOf("path", "/y")))
        val blog = m(35128, listOf("d", "blog"), listOf("title", "Diary"), listOf("path", "/a", SHA_A.uppercase()))!!
        assertEquals(listOf("blog", "Diary"), listOf(blog.d, blog.title))
        assertEquals(mapOf("/a" to SHA_A), blog.version.paths)
    }

    @Test
    fun `the newest of each site, the root first`() {
        val all = listOf(Triple("b", 1L, "old"), Triple("", 3L, "r"), Triple("b", 2L, "new"), Triple("a", 1L, "zz"), Triple("a", 1L, "aa"))
            .map { NsiteHostLogic.Manifest(it.first, null, ver(it.third, it.second)) }
        assertEquals("a tie goes to the lower id", listOf("r", "aa", "new"), NsiteHostLogic.newest(all).map { it.version.id })
    }

    @Test
    fun `the phone moves on only with every file`() {
        val old = ver("old", 1)
        val new = ver("new", 2, mapOf("/index.html" to SHA_A, "/x" to SHA_B))
        assertEquals(old, NsiteHostLogic.phoneVersion(old, new, setOf(SHA_A)))
        assertEquals(new, NsiteHostLogic.phoneVersion(old, new, setOf(SHA_A, SHA_B)))
        assertEquals("never back to an older one", new, NsiteHostLogic.phoneVersion(new, old, setOf(SHA_A, SHA_B)))
    }

    @Test
    fun `the lines are the iPhone's`() {
        assertEquals("All 9 of its files are on this phone.", NsiteHostLogic.filesLine(9, 9))
        assertEquals("Its 1 file is on this phone.", NsiteHostLogic.filesLine(1, 1))
        assertEquals("7 of 9 files are on this phone. The rest show as not found until they sync.", NsiteHostLogic.filesLine(7, 9))
        assertEquals("Your site has no files.", NsiteHostLogic.filesLine(0, 0))
        val site = NsiteSite(ME, "", "My site", 8080, version = ver("r", 1_797_940_800, mapOf("/a" to SHA_A, "/b" to SHA_B)), bytes = 1_234_567)
        assertEquals("2 files, 1.2 MB, updated Dec 22, 2026", NsiteHostLogic.detailLine(site, Locale.US, ZoneOffset.UTC))
        val far = site.copy(version = ver("r", Long.MAX_VALUE), bytes = 0)
        assertEquals("a date out of range is left out", "1 file", NsiteHostLogic.detailLine(far, Locale.US, ZoneOffset.UTC))
    }
}
