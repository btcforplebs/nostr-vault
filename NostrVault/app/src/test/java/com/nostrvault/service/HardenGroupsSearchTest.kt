package com.nostrvault.service

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.GlobalSearchResults
import com.nostrvault.data.model.MuteRules
import com.nostrvault.data.model.MutedThings
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** Inbox relays stay on the public network, search applies mute rules, private bookmarks resolve locally first. */
class HardenGroupsSearchTest {

    // ── Inbox relays ──

    @Test fun inboxRelaysAreOnlyPublicWss() {
        for (url in listOf("wss://relay.example.com", "wss://relay.example.com:444/inbox", "wss://[2001:db8::1]")) {
            assertTrue(url, InboxTargets.isPublicRelay(url))
        }
        for (url in listOf("ws://relay.example.com", "wss://localhost.", "wss://127.0.0.2", "wss://[::ffff:127.0.0.1]",
            "wss://192.168.1.5", "wss://10.0.0.1:7777", "wss://172.20.1.1", "wss://169.254.1.1", "wss://100.64.0.1",
            "wss://nas.local", "wss://[fe80::1]", "wss://[fd00::1]", "wss://abc.onion", "wss://intranet", "https://relay.example.com")) {
            assertFalse(url, InboxTargets.isPublicRelay(url))
        }
        val alice = "a".repeat(64)
        val out = InboxTargets.relays(listOf(alice), mapOf(alice to listOf("wss://192.168.1.5", "wss://localhost.", "wss://one.example")))
        assertEquals(listOf("wss://one.example"), out)
    }

    // ── Search mute rules ──

    private fun note(id: String, content: String, pubkey: String = "f".repeat(64)) =
        FeedNote.fromEvent(id, pubkey, content, emptyList(), 1_700_000_000L, 1, null)

    @Test fun searchDropsNotesYourMuteRulesHide() {
        val me = "e".repeat(64)
        val results = GlobalSearchResults(
            notes = listOf(note("1".repeat(64), "buy crypto now"), note("2".repeat(64), "sunset"), note("3".repeat(64), "my crypto note", me)),
        )
        val out = SearchBlockFilter.applyMutes(results, MuteRules(MutedThings(words = listOf("crypto"))), setOf(me))
        assertEquals(listOf("2".repeat(64), "3".repeat(64)), out.notes.map { it.id })
        assertEquals(results, SearchBlockFilter.applyMutes(results, MuteRules(MutedThings()), setOf(me)))
        // Wired into the search screen's visible results.
        val vm = File("src/main/java/com/nostrvault/ui/screens/search/SearchPage.kt").readText()
        assertTrue(Regex("""SearchBlockFilter\.applyMutes\(\s*unblocked,""").containsMatchIn(vm))
    }

    // ── Private bookmarks ──

    private val me = "c".repeat(64)
    private val pub1 = "1".repeat(64)
    private val priv1 = "2".repeat(64)
    private val priv2 = "3".repeat(64)

    private fun ev(id: String): JsonObject = buildJsonObject {
        put("id", id); put("pubkey", "d".repeat(64)); put("created_at", 1_700_000_000L); put("kind", 1)
        put("tags", buildJsonArray { }); put("content", "x"); put("sig", "0".repeat(128))
    }

    @Test fun privateBookmarksAskTheVaultFirstAndNeverReadRelays() = runBlocking {
        val config = mockk<ConfigStore>(relaxed = true)
        every { config.activeAccountHexPubkey } returns MutableStateFlow(me)
        val service = BookmarkService(config, mockk(relaxed = true))
        val asked = mutableListOf<Pair<Set<String>, List<String>>>()
        service.verify = { true }
        service.relays = { BookmarkService.Relays(listOf("ws://vault"), listOf("wss://own.example"), listOf("wss://read.example")) }
        service.privateNow = { setOf(BookmarkList.Entry.Event(priv1), BookmarkList.Entry.Event(priv2)) }
        service.query = { filters, urls ->
            val ids = Regex("[0-9a-f]{64}").findAll(filters.single()).map { it.value }.toSet()
            asked += ids to urls
            // The vault holds priv1 only.
            if (urls == listOf("ws://vault")) ids.filter { it == priv1 }.map(::ev) else ids.map(::ev)
        }
        val found = service.events(listOf(pub1, priv1, priv2).map { BookmarkList.Entry.Event(it) })
        assertEquals(setOf(pub1, priv1, priv2), found.keys.map { (it as BookmarkList.Entry.Event).id }.toSet())
        assertEquals(setOf(pub1, priv1, priv2) to listOf("ws://vault"), asked[0])
        for ((ids, urls) in asked.drop(1)) {
            assertFalse("found in the vault, never sent out", priv1 in ids)
            if (priv2 in ids) assertEquals("private ids go only to own relays", listOf("wss://own.example"), urls)
        }
        assertTrue(asked.any { (ids, urls) -> priv2 in ids && urls == listOf("wss://own.example") })
        assertTrue(asked.any { (ids, urls) -> pub1 in ids && "wss://read.example" in urls })
    }

    // ── Vault search over every account ──

    private fun list(id: String, by: String, at: Long, content: String = "", vararg ids: String): JsonObject = buildJsonObject {
        put("id", id); put("pubkey", by); put("created_at", at); put("kind", BookmarkList.KIND); put("content", content)
        put("tags", buildJsonArray { ids.forEach { add(buildJsonArray { add(JsonPrimitive("e")); add(JsonPrimitive(it)) }) } })
        put("sig", "0".repeat(128))
    }

    @Test fun anotherAccountsPrivateBookmarksStayShutAndNoSignerIsAsked() = runBlocking {
        val config = mockk<ConfigStore>(relaxed = true)
        every { config.activeAccountHexPubkey } returns MutableStateFlow(me)
        // Strict: any call on it, decrypting included, fails the test.
        val service = BookmarkService(config, mockk<NostrService>())
        val other = "e".repeat(64)
        service.verify = { true }
        service.query = { _, _ -> listOf(list("a".repeat(64), other, 1, "", pub1), list("b".repeat(64), other, 2, "sealed", priv2)) }
        assertEquals("the newest list, public part only", listOf(BookmarkList.Entry.Event(priv2)), service.savedEntries(other, listOf("ws://vault")).entries)
        assertTrue(service.openedPrivate(other).isEmpty())
    }

    @Test fun anotherAccountsPrivateBookmarkIsNeverAskedOfAReadRelay() = runBlocking {
        val config = mockk<ConfigStore>(relaxed = true)
        every { config.activeAccountHexPubkey } returns MutableStateFlow(me)
        val service = BookmarkService(config, mockk())
        val other = "e".repeat(64)
        val askedFor = mutableListOf<String>()
        val asked = mutableListOf<Pair<Boolean, List<String>>>()
        service.verify = { true }
        service.relays = { hex -> askedFor += hex; BookmarkService.Relays(listOf("ws://vault"), listOf("wss://$hex.example"), listOf("wss://read.example")) }
        service.query = { filters, urls -> asked += (priv1 in filters.single()) to urls; emptyList() }
        service.events(listOf(pub1, priv1).map { BookmarkList.Entry.Event(it) }, other, setOf(BookmarkList.Entry.Event(priv1)))
        assertEquals(listOf(other), askedFor)
        assertTrue(asked.none { (private, urls) -> private && "wss://read.example" in urls })
        assertTrue(asked.any { (private, urls) -> private && urls == listOf("wss://$other.example") })
    }
}
