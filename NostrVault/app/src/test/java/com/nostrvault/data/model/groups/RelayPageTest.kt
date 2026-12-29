package com.nostrvault.data.model.groups

import com.nostrvault.data.model.LiveStream
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * A group relay's page: what it lists, and which services count as found. The
 * answers are the ones gang.nostrvault.app (Pyramid 1.5.1) and
 * pyramid.fiatjaf.com (1.5.0) gave on 2026-12-26. Apple twin: RelayPageTests.
 */
class RelayPageTest {
    private val url = "wss://groups.example"
    private val relay = "c".repeat(64)
    private val stranger = "d".repeat(64)
    private val host = "a".repeat(64)
    private val rules = RelayServiceRules

    @Test fun theInfoPage() {
        val full = RelayPageInfo.of(
            """{"name":" the pyramid ","description":"Clubs.","icon":"https://a.example/i.png","banner":"http://a.example/b.png",
            "pubkey":"$stranger","self":"$relay","supported_nips":[1,29,"50",63],"supported_grasps":["GRASP-01"],
            "software":"https://github.com/fiatjaf/pyramid"}""",
        )!!
        assertEquals("the pyramid", full.name)
        assertEquals("https://a.example/i.png", full.iconUrl)
        assertNull("https only", full.bannerUrl)
        assertEquals(relay, full.relayKey)
        assertEquals(relay, full.selfKey)
        assertEquals(listOf(1, 29, 50, 63), full.nips)
        assertTrue(full.hostsCode)
        assertTrue(full.isPyramid)
        val bare = RelayPageInfo.of("""{"pubkey":"$stranger","supported_grasps":[]}""")!!
        assertEquals(stranger, bare.relayKey)
        assertNull("the owner's key isn't the relay's own", bare.selfKey)
        assertFalse(bare.hostsCode)
        assertFalse(bare.isPyramid)
        assertNull(RelayPageInfo.of("<!doctype html>"))
    }

    private fun answer(status: Int, body: String = "", headers: Map<String, String> = emptyMap()) = RelayServiceRules.Answer(status, headers, body)

    @Test fun onlyTheRightAnswerIsAYes() {
        val web = answer(200, "<!doctype html>")
        assertTrue(rules.hostsVoice(answer(204)))
        assertFalse(rules.hostsVoice(answer(404)))
        assertFalse(rules.hostsVoice(web))
        assertTrue(rules.storesFiles(answer(401, "", mapOf("x-reason" to "missing \"Authorization\" header"))))
        assertFalse("any site can ask for a sign-in", rules.storesFiles(answer(401)))
        assertFalse(rules.storesFiles(answer(404)))
        assertTrue(rules.answersSites(answer(400, "missing domain parameter\n")))
        assertFalse(rules.answersSites(web))
        assertTrue(rules.listsSites(answer(200, "<p>sites served at</p>")))
        assertFalse(rules.listsSites(web))
        assertTrue(rules.streams(answer(403, "no publisher\n")))
        assertFalse(rules.streams(answer(403, "Forbidden")))
        assertFalse(rules.streams(web))
        assertTrue(rules.plays(answer(200, "#EXTM3U\n#EXT-X-VERSION:3")))
        assertFalse(rules.plays(web))
        assertFalse(rules.plays(answer(403, "no publisher")))
    }

    /** As pyramid.fiatjaf.com sends it, with one feed renamed. */
    private val page = """
        <a href="/popular/">popular</a><nav class="x"><a href="/" class="y">invite tree</a>
        <a href="https://fevela.me/?r={url}"><span x-init="${'$'}el.href.split('/')">browse</span></a><div><button>services <svg></svg></button>
        <a href="/groups/" class="p-2 hover:x">groups</a><a href="/grasp/">grasp</a><a href="/paywall/">paywall</a>
        <a href=/linkpreview/>linkpreview</a><a href="/wot/">wot</a></div>
        <a href="/local/" class="b">local <span class="c">&nbsp;(internal)</span></a><a href="/inbox/">inbox </a>
        <a href="/lux/">lux (popular)</a><a href="/bookmarks/">bookmarks </a><a href="/stats">stats</a>
        </nav><a href="/inbox2/">inbox</a>
    """

    @Test fun theMenu() {
        val menu = rules.menu(page)
        assertEquals(listOf("/groups", "/grasp", "/paywall", "/linkpreview", "/wot", "/local", "/inbox", "/lux", "/bookmarks", "/stats"), menu.map { it.path })
        assertEquals("local (internal)", menu.first { it.path == "/local" }.text)
        assertEquals("linkpreview", menu.first { it.path == "/linkpreview" }.text)
        assertTrue(rules.menu("<html>nothing</html>").isEmpty())
        val feeds = rules.feedCandidates(menu)
        assertEquals(listOf("/inbox", "/lux", "/bookmarks", "/local", "/personal"), feeds.map { it.path })
        assertEquals(
            listOf(RelayFeed.Kind.INBOX, RelayFeed.Kind.POPULAR, RelayFeed.Kind.BOOKMARKS, RelayFeed.Kind.INTERNAL, RelayFeed.Kind.PERSONAL),
            feeds.map { it.kind },
        )
        assertEquals("usually left out of the menu", listOf("/internal", "/personal"), rules.feedCandidates(emptyList()).map { it.path })
    }

    @Test fun whatTheRelaySaysItself() {
        val info = RelayPageInfo(nips = listOf(29, 50, 63), hostsCode = true)
        assertEquals(
            listOf(RelayService.CODE, RelayService.SEARCH, RelayService.PAID_POSTS, RelayService.LINK_PREVIEWS),
            rules.listed(info, rules.menu(page)),
        )
        assertEquals(listOf(RelayService.CODE, RelayService.SEARCH), rules.listed(info, emptyList()))
        assertTrue(rules.listed(RelayPageInfo(), emptyList()).isEmpty())
    }

    @Test fun aFeedIsOnOnlyWithTheRelaysOwnKey() {
        val main = RelayPageInfo(selfKey = relay)
        val its = RelayPageInfo(name = "popular", selfKey = relay)
        val feed = RelayFeed(RelayFeed.Kind.POPULAR, "/lux")
        assertNull("switched off: 200, but no self", rules.confirmed(feed, its.copy(selfKey = null), main))
        assertNull(rules.confirmed(feed, null, main))
        assertNull(rules.confirmed(feed, its.copy(selfKey = stranger), main))
        assertNull("neither names a key", rules.confirmed(feed, RelayPageInfo(), RelayPageInfo()))
        assertEquals("Popular", rules.confirmed(feed, its, main)?.title)
        assertEquals("its path, not a name", "Popular", rules.confirmed(feed, its.copy(name = "Lux"), main)?.title)
        assertEquals("Lux Picks", rules.confirmed(feed, its.copy(name = "Lux Picks"), main)?.title)
    }

    @Test fun whoMayRead() {
        assertEquals(RelayFeed.Readers.ANYONE, rules.readers(null))
        assertEquals(RelayFeed.Readers.MEMBERS, rules.readers("auth-required: members only"))
        assertEquals(RelayFeed.Readers.MEMBERS, rules.readers("restricted: no"))
        assertNull(rules.readers("error: try later"))
        assertEquals("wss://groups.example/bookmarks/all", RelayFeed(RelayFeed.Kind.BOOKMARKS, "/bookmarks").address(url))
        assertEquals("wss://groups.example/lux", RelayFeed(RelayFeed.Kind.POPULAR, "/lux").address(url))
    }

    private fun stream(d: String, status: String = "live", at: Long = 10, by: String = host, address: String = "https://groups.example/stream/live/$host.m3u8") =
        LiveStream.from(by, at, listOf(listOf("d", d), listOf("status", status), listOf("streaming", address)))!!

    @Test fun onlyTheStreamersOwnEventCounts() {
        fun live(vararg s: LiveStream, blocked: Set<String> = emptySet(), on: String = url) =
            rules.liveCandidates(s.toList(), on, blocked).map { it.address.substringAfterLast(':') }
        assertEquals(listOf("b", "a"), live(stream("a"), stream("b", at = 20)))
        assertTrue("the newest one ended it", live(stream("a"), stream("a", status = "ended", at = 20)).isEmpty())
        assertTrue("someone else's stream", live(stream("a", by = stranger)).isEmpty())
        assertTrue(live(stream("a", address = "https://other.example/stream/live/$host.m3u8")).isEmpty())
        assertTrue(live(stream("a", address = "https://groups.example/stream/live/$host.m3u8?x=1")).isEmpty())
        assertTrue(live(stream("a"), blocked = setOf(host)).isEmpty())
        assertTrue(live(stream("a"), on = "$url/path").isEmpty())
    }

    private var n = 0
    private fun event(kind: Int, vararg tags: List<String>, at: Long = 1, by: String = relay) =
        GroupWireEvent.of((++n).toString().padStart(64, '0'), by, at, kind, tags.toList(), "")
    private fun t(vararg s: String) = s.toList()

    @Test fun theRelaysGroups() {
        val book = RelayGroupBook(url, relay)
        book.add(event(39000, t("d", "b"), t("name", "Birds")))
        book.add(event(39000, t("d", "c"), t("name", "Closed"), t("closed")))
        book.add(event(39000, t("d", "a"), t("name", "Apples"), t("livekit")))
        book.add(event(39000, t("d", "x"), t("name", "[deleted]"), t("private"), t("hidden"), t("closed")))
        book.add(event(39000, t("d", "f"), t("name", "Fake"), by = stranger))
        book.add(event(39002, t("d", "b"), t("p", host), t("p", stranger)))
        book.add(event(39004, t("d", "a"), t("participant", host)))
        assertEquals(listOf("Apples", "Birds", "Closed"), book.groups().map { it.info.name })
        book.add(event(9, t("h", "b"), at = 50, by = host))
        book.add(event(9, t("h", "b"), at = 40, by = host))
        book.add(event(9, t("h", "c"), at = 90, by = host))
        book.add(event(9, t("h", "nobody"), at = 90, by = host))
        val groups = book.groups()
        assertEquals("the last active one first", listOf("Birds", "Apples", "Closed"), groups.map { it.info.name })
        assertEquals("invite only: never", listOf(50L, null, null), groups.map { it.lastAt })
        assertEquals(listOf(2, null, null), groups.map { it.members })
        assertEquals(listOf(null, listOf(host), null), groups.map { it.voice })
        book.add(event(39000, t("d", "b"), t("name", "Old"), at = 0))
        book.add(event(39000, t("d", "a"), t("name", "Zebras"), at = 5))
        assertEquals(listOf("Birds", "Closed", "Zebras"), book.groups().map { it.info.name })
    }

    @Test fun onlyOpenGroupsAreAskedForTheirLastMessage() {
        val book = RelayGroupBook(url, relay)
        repeat(12) { book.add(event(39000, t("d", "g$it"))) }
        book.add(event(39000, t("d", "closed"), t("closed")))
        book.add(event(39000, t("d", "private"), t("private")))
        val asked = RelayGroupBook.lastFilters(book.groups())
        assertEquals(listOf(10, 2), asked.map { it.size })
        assertTrue(asked.flatten().all { it["limit"] == JsonPrimitive(1) })
        assertFalse(asked.flatten().any { ((it["#h"] as JsonArray).first() as JsonPrimitive).content in listOf("closed", "private") })
        assertTrue(RelayGroupBook.lastFilters(emptyList()).isEmpty())
    }

    @Test fun aRelayWithoutAKeyListsNothing() {
        val book = RelayGroupBook(url, null)
        book.add(event(39000, t("d", "b"), t("name", "Birds")))
        assertTrue(book.groups().isEmpty())
    }

    @Test fun yourGroupRelays() {
        val list = GroupRelay.list(listOf(GroupRef("wss://b.example", "1"), GroupRef("wss://a.example", "1"), GroupRef("wss://b.example", "2")))
        assertEquals(listOf("wss://b.example", "wss://a.example"), list.map { it.url })
        assertEquals(listOf("You're in 2 of its groups", "You're in 1 of its groups"), list.map { it.line })
    }

    @Test fun openKeepsYourOwnPickForTheWayBack() {
        val first = RelayVisitedFeed.opening("wss://r/a", "A", "me", listOf("wss://mine"), null)
        assertEquals(listOf("wss://mine"), first.before)
        val second = RelayVisitedFeed.opening("wss://r/b", "B", "me", listOf("wss://r/a"), first)
        assertEquals("from feed to feed", listOf("wss://mine"), second.before)
        assertEquals(listOf("wss://mine"), RelayVisitedFeed.opening("wss://r/b", "B", "me", listOf("wss://r/b"), second).before)
        assertEquals("picked by hand since", listOf("wss://new"), RelayVisitedFeed.opening("wss://r/a", "A", "me", listOf("wss://new"), second).before)
        assertEquals("another account's visit is not yours", listOf("wss://r/b"), RelayVisitedFeed.opening("wss://r/a", "A", "you", listOf("wss://r/b"), second).before)
        assertFalse(second.isOn("me", listOf("wss://r/b", "wss://x")))
    }
}
