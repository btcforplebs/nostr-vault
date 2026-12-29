package com.nostrvault.ui.screens.browser

import android.content.Context
import android.net.Uri
import android.webkit.WebResourceRequest
import android.webkit.WebView
import com.nostrvault.fips.FipsUrl
import com.nostrvault.fips.MeshPage
import com.nostrvault.fips.MeshSiteFetcher
import io.mockk.Runs
import io.mockk.every
import io.mockk.just
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.unmockkObject
import io.mockk.verify
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/**
 * Saved sites in the in-app browser: what can be saved, the file, and that a page can't reach any of it. Every
 * site here is made up (iOS/Mac: SavedSitesTests.swift).
 */
class SavedSitesTest {
    @get:Rule val temp = TemporaryFolder()

    private val mine = "npub1690jjwlmcpj0up5qtacx05sxl86ec5d6tflpyhjxr25hqenl7pls9keeq0"
    private val home by lazy { File(temp.root, "no_backup") }
    private val file by lazy { SavedSitesFile(File(home, "saved_sites.json")) }

    private fun address(url: String) = SavedSite.addressFor(url)
    private fun names(store: SavedSitesStore) = store.sites.map { it.name }
    private fun filled(vararg names: String) = SavedSitesStore(file).apply {
        for (name in names) assertTrue(save("https://$name.example/", name))
    }
    private fun damage(text: String): ByteArray {
        home.mkdirs()
        file.file.writeText(text)
        return text.toByteArray()
    }

    // What can be saved

    @Test fun fipsSitesOnAnyPortAndWebPagesCanBeSaved() {
        for ((from, to) in listOf(
            "http://$mine.fips/a?b=1#c" to "http://$mine.fips/a?b=1#c",
            "http://$mine.fips:8080/" to "http://$mine.fips:8080/",
            "https://$mine.fips:80" to "http://$mine.fips/",
            "http://me:secret@$mine.fips:81/" to "http://$mine.fips:81/",
            "HTTPS://Example.COM" to "https://example.com/",
            "https://example.com:443/A" to "https://example.com/A",
            "http://example.com:8080/a%20b" to "http://example.com:8080/a%20b",
            "https://example.com?q=1" to "https://example.com/?q=1",
            "https://example.com/a?b=c|d#e" to "https://example.com/a?b=c|d#e",
            "https://me:secret@example.com/" to "https://example.com/",
            "http://[::1]:3000/x" to "http://[::1]:3000/x",
        )) {
            assertEquals(from, to, address(from))
            assertEquals("saving it again is the same site", to, address(to))
        }
    }

    @Test fun nothingElseCanBeSaved() {
        for (bad in listOf(
            "", "about:blank", "data:text/html,hi", "javascript:alert(1)", "file:///etc/hosts", "content://x/y",
            "blob:https://example.com/1", "nostr:$mine", "lightning:lnbc1", "mailto:a@example.com", "intent://x#Intent;end",
            "nvleave:https%3A%2F%2Fexample.com", "http://site.fips/", "https://a.$mine.fips/", "http://$mine%2Efips/", "http://fips/",
            "ftp://example.com/", "nostrvault://x", "https://", "https:///a", "https://example.com:99999/", "https://exa mple.com/",
            "https://example.com\\@evil.example/", "https://example.com/\n", "https://example.com/" + "a".repeat(SavedSite.MAX_ADDRESS),
        )) {
            assertNull(bad, address(bad))
            assertFalse(bad, SavedSitesStore(file).save(bad, "x"))
        }
        assertFalse(file.file.exists())
    }

    @Test fun theSavedAddressOpensTheSamePage() {
        val mesh = address("http://$mine.fips:8080/a?b=1#c")!!
        assertEquals(FipsUrl.Route.Mesh(mesh), FipsUrl.route(mesh, inApp = true))
        val web = address("https://example.com/a?b=c|d")!!
        assertEquals(FipsUrl.Route.Web(web), FipsUrl.route(web, inApp = true))
    }

    /** A page keeps characters such as `|` in its address; a `.fips` one saved with them opens over the mesh again. */
    @Test fun aFipsSiteWithOddCharactersIsSavedAndOpensOnTheMesh() {
        for (rest in listOf("/a?b|c", "/{1}|2#x|y", "/?q={\"a\":[1]}", "/%zz^`")) {
            val site = "http://$mine.fips$rest"
            assertEquals(site, address("https://$mine.fips:80$rest"))
            assertEquals(FipsUrl.Route.Mesh(site), FipsUrl.route(site, inApp = false))
            assertTrue(SavedSite(name = "", address = site).isMesh)
            assertNull("not an npub", address("http://site.fips$rest"))
        }
    }

    // Names

    @Test fun theNameStartsAsThePagesTitle() {
        val site = "http://$mine.fips:8080/"
        val host = "npub1690jj…9keeq0.fips"
        assertEquals("My printer", SavedSite.suggestedName("  My\n printer ", site))
        assertEquals(host, SavedSite.suggestedName("", site))
        for (own in MeshPage.entries.map { it.title } + "Leaves the mesh") assertEquals(own, host, SavedSite.suggestedName(own, site))
        assertEquals("example.com", SavedSite.suggestedName(null, "https://example.com:8443/a"))
        assertEquals("a WebView names a page without a title by its address", "example.com", SavedSite.suggestedName("example.com/a", "https://example.com/a"))
        assertTrue(MeshPage.leaveHtml("https://example.com/").contains("<title>Leaves the mesh</title>"))
    }

    @Test fun aPageCannotDressUpItsName() {
        assertEquals("ab c", SavedSite.cleanName("a\u202Eb\u0000c\u2066"))
        assertEquals("", SavedSite.cleanName("\u200B\u200D\uFE0F\u3164"))
        assertEquals("👩‍👩‍👧 home", SavedSite.cleanName("👩‍👩‍👧 home"))
        assertEquals(SavedSite.MAX_NAME, SavedSite.cleanName("x".repeat(5000)).length)
        val cut = SavedSite.cleanName("🙂".repeat(300))
        assertEquals("never half an emoji", cut, cut.toByteArray().decodeToString())
    }

    @Test fun theListShowsTheHostAndPort() {
        fun shown(address: String) = SavedSite(name = "", address = address).shownAddress
        assertEquals("npub1690jj…9keeq0.fips:8080/", shown("http://$mine.fips:8080/"))
        assertEquals("npub1690jj…9keeq0.fips", shown("http://$mine.fips/"))
        assertEquals("example.com", shown("https://example.com/"))
        assertEquals("example.com/a/", shown("https://example.com/a/"))
        assertEquals("http://example.com/a?b", shown("http://example.com/a?b"))
    }

    // The list

    @Test fun saveRenameMoveRemoveAndReadBack() {
        val store = filled("a", "b", "c", "d")
        store.save("https://b.example/", "B")
        assertEquals("the same address is renamed, not added twice", listOf("a", "B", "c", "d"), names(store))
        store.rename(store.sites[0], "  ")
        assertEquals("never a blank row", "a.example", store.sites[0].name)
        store.move(store.sites[0], -1)
        store.move(store.sites[3], 1)
        assertEquals("the ends stay", listOf("a.example", "B", "c", "d"), names(store))
        store.move(store.sites[0], 1)
        store.move(store.sites[3], -1)
        assertEquals(listOf("B", "a.example", "d", "c"), names(store))
        store.remove(store.sites[0])
        assertEquals(listOf("a.example", "d", "c"), names(store))
        assertEquals("the next start reads the same list", store.sites, SavedSitesStore(file).sites)
        assertEquals("no half-written file is left", listOf("saved_sites.json"), home.list()!!.toList())
    }

    // A damaged file

    @Test fun aDamagedFileIsKeptAndNeverWrittenOver() {
        fun row(id: String, address: String) = """{"id":"$id","name":"a","address":"$address"}"""
        val sound = row("1", "https://a.example/")
        for (text in listOf(
            "", "{", "[]", "null", "\u0000\u0001", """{"version":2,"sites":[]}""", """{"version":1}""",
            """{"version":1,"sites":[],"folders":[]}""", """{"version":1,"sites":[${row("1", "file:///etc/hosts")}]}""",
            """{"version":1,"sites":[${row("1", "")}]}""", """{"version":1,"sites":[$sound,$sound]}""",
            """{"version":1,"sites":[$sound,${row("2", "https://a.example/")}]}""",
        )) {
            val bytes = damage(text)
            val store = SavedSitesStore(file)
            assertTrue(text, store.unreadable)
            assertFalse(text, store.save("https://b.example/", "b"))
            assertArrayEquals(text, bytes, file.file.readBytes())
        }
        home.resolve("saved_sites.json").writeBytes(byteArrayOf(0x22, 0xFF.toByte(), 0xFE.toByte()))
        assertTrue("not text", SavedSitesStore(file).unreadable)
        damage("""{"version":1,"sites":[$sound]}""")
        assertEquals("the sound one reads", listOf("a"), names(SavedSitesStore(file)))
    }

    @Test fun aFolderInItsPlaceIsNotAnEmptyList() {
        file.file.mkdirs()
        assertTrue(SavedSitesStore(file).unreadable)
    }

    @Test fun aFileDamagedWhileTheAppRunsIsNotWrittenOver() {
        val store = filled("a", "b")
        val site = store.sites[0]
        val bytes = damage("half a fi")
        assertFalse(store.remove(site))
        assertTrue(store.unreadable)
        assertArrayEquals(bytes, file.file.readBytes())
    }

    @Test fun aNewListKeepsTheOldFile() {
        val bytes = damage("half a fi")
        val store = SavedSitesStore(file)
        store.startNewList()
        assertFalse(store.unreadable)
        assertTrue(store.save("https://b.example/", "b"))
        val kept = home.listFiles { f -> f.name.startsWith("saved_sites.unreadable-") }!!
        assertArrayEquals(bytes, kept.single().readBytes())
        store.startNewList()
        assertEquals("a list that reads is never set aside", listOf("b"), names(store))
        damage("again")
        val first = file.setAside(nowMs = 5_000)
        damage("and again")
        assertFalse("two in one second both stay", first == file.setAside(nowMs = 5_000))
        assertEquals("again", first.readText())
    }

    @Test fun aChangeTheDiskRefusesIsSaidAndUndone() {
        val store = filled("a", "b")
        // A folder where the new file is written first: the write fails.
        File(home, "saved_sites.json.tmp/x").mkdirs()
        assertFalse(store.remove(store.sites[0]))
        assertTrue(store.changeFailed)
        assertEquals(listOf("a", "b"), names(store))
        assertEquals(listOf("a", "b"), names(SavedSitesStore(file)))
    }

    // Only on this device

    @Test fun theFileIsLeftOutOfBackups() {
        val context = mockk<Context> { every { noBackupFilesDir } returns home }
        assertEquals("Android never backs this folder up", home, SavedSitesFile.of(context).file.parentFile)
        for (rules in listOf("backup_rules", "data_extraction_rules")) {
            assertFalse(rules, File("src/main/res/xml/$rules.xml").readText().contains("saved_sites"))
        }
    }

    private val main = File("src/main/java")
    private fun source(name: String) = File(main, "com/nostrvault/ui/screens/browser/$name.kt").readText()
    private fun filesWith(text: String) = main.walk().filter { it.extension == "kt" && text in it.readText() }.map { it.nameWithoutExtension }.toSet()

    @Test fun theListFetchesNothingAndLogsNothing() {
        for (name in listOf("SavedSite", "SavedSitesFile", "SavedSitesStore", "SavedSitesScreen")) {
            for (banned in listOf("OkHttp", "AsyncImage", "AvatarImage", "coil", "LinkPreview", "HttpURLConnection", "WebView(", "Log.", "println",
                "Timber", "SharedPreferences", "NostrService", "ConfigStore")) {
                assertFalse("$name: $banned", banned in source(name))
            }
        }
    }

    // A page

    @Test fun onlyTheBrowsersOwnScreensReachTheList() {
        assertEquals(setOf("SavedSitesStore", "SavedSitesScreen", "InAppBrowserScreen"), filesWith("SavedSitesStore"))
        assertEquals(setOf("SavedSitesStore", "SavedSitesFile"), filesWith("SavedSitesFile"))
        assertEquals("only a tap in the list opens one", setOf("InAppBrowserScreen"), filesWith(".openSaved("))
        for (bridge in listOf("addJavascriptInterface(", "addWebMessageListener(", "postWebMessage(")) {
            for (name in listOf("InAppBrowserModel", "FipsWebViewClient", "InAppBrowserScreen", "InAppBrowserActivity")) {
                assertFalse("$name: $bridge", bridge in source(name))
            }
        }
        assertTrue("allowFileAccess = false" in source("InAppBrowserModel") && "allowContentAccess = false" in source("InAppBrowserModel"))
    }

    @Test fun aPageCannotReadTheFile() {
        for (url in listOf("file:///data/user/0/com.nostrvault.app/no_backup/saved_sites.json", "content://com.nostrvault.app/saved_sites.json")) {
            for (fromMesh in listOf(true, false)) {
                assertEquals(FipsUrl.Navigation.Refuse, FipsUrl.navigation(url, isMainFrame = true, fromMesh = fromMesh))
            }
        }
    }

    /** A saved page of the reader's own device, opened from the list, still opens no other port of theirs. */
    @Test fun aSavedPageGetsNoNewPowers() {
        mockkObject(MeshProxy)
        try {
            every { MeshProxy.set(any(), any(), any()) } just Runs
            val saved = "http://$mine.fips:8080/panel"
            val other = "http://$mine.fips:8081/do"
            SavedSitesStore(file).run { save(saved, "panel"); save(other, "other") }
            val read = mutableListOf<String>()
            val asked = mutableListOf<String>()
            val mustType = mutableListOf<String>()
            val arrived = mutableListOf<String>()
            var touched = false
            val fetcher = mockk<MeshSiteFetcher> { every { fetch(any(), any(), any(), any(), any(), any()) } answers { read += secondArg<String>(); MeshSiteFetcher.Reply.Page("panel") } }
            val view = mockk<WebView>(relaxed = true) { every { url } returns saved }
            val client = FipsWebViewClient(fetcher, guardInstalled = true, ownDevices = { setOf(mine) }, takeTouch = { touched })
                .apply { onOpenMesh = { asked += it }; onMustType = { mustType += it }; onArrived = { arrived += it } }
            fun request(to: String, gesture: Boolean) = mockk<WebResourceRequest>(relaxed = true) {
                val uri = mockk<Uri> { every { this@mockk.toString() } returns to }
                every { url } returns uri; every { isForMainFrame } returns true; every { hasGesture() } returns gesture; every { method } returns "GET"
            }
            client.allowMesh(saved)
            client.shouldInterceptRequest(view, request(saved, false))
            client.doUpdateVisitedHistory(view, saved, false)
            assertEquals(listOf(saved), read)
            assertEquals(listOf(saved), arrived)

            assertTrue("a script", client.shouldOverrideUrlLoading(view, request(other, false)))
            assertEquals("not even a question", emptyList<String>(), mustType)
            touched = true
            assertTrue("a tapped link, though that address is saved too", client.shouldOverrideUrlLoading(view, request(other, true)))
            assertEquals(listOf(other), mustType)
            client.shouldInterceptRequest(view, request(other, true))
            client.doUpdateVisitedHistory(view, other, false)
            assertEquals("nothing else was asked for", listOf(saved), read)
            assertEquals("the star has nothing to save on a refused page", listOf(saved, ""), arrived)
            assertEquals(emptyList<String>(), asked)
            verify(exactly = 0) { view.loadUrl(any()) }
        } finally {
            unmockkObject(MeshProxy)
        }
        val model = source("InAppBrowserModel")
        assertEquals("only the list's tap passes a saved address", 1, Regex("saved = site\\.address").findAll(model).count())
        assertEquals(1, Regex("fun openSaved").findAll(model).count())
    }

    /** Before its first page a web view paints over the whole window; clipped, Done and the address bar stay in sight. */
    @Test fun theEmptyPageDoesNotCoverTheAddressBar() {
        assertTrue(Regex("AndroidView\\(factory = \\{ model\\.webView \\}.*clipToBounds\\(\\)").containsMatchIn(source("InAppBrowserScreen")))
    }

    /** The star names the page that arrived, not one still on its way, and nothing for the browser's own pages. */
    @Test fun theStarSavesThePageOnScreen() {
        mockkObject(MeshProxy)
        try {
            every { MeshProxy.set(any(), any(), any()) } just Runs
            val view = mockk<WebView>(relaxed = true)
            val arrived = mutableListOf<String>()
            val client = FipsWebViewClient(mockk<MeshSiteFetcher>(relaxed = true), guardInstalled = true, ownDevices = { emptySet() }, takeTouch = { false }).apply { onArrived = { arrived += it } }
            client.onPageStarted(view, "https://later.example/", null)
            assertEquals(emptyList<String>(), arrived)
            client.doUpdateVisitedHistory(view, "https://example.com/", false)
            assertEquals(listOf("https://example.com/"), arrived)
        } finally {
            unmockkObject(MeshProxy)
        }
        assertEquals("one place sets it, from the page that arrived", 1, Regex("addressToSave = ").findAll(source("InAppBrowserModel")).count())
    }
}
