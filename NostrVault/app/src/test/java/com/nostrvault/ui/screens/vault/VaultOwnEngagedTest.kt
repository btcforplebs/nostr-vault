package com.nostrvault.ui.screens.vault

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.relay.HavenConfig
import com.nostrvault.service.BookmarkList
import com.nostrvault.service.BookmarkService
import com.nostrvault.service.FeedService
import com.nostrvault.service.NostrService
import com.nostrvault.service.decryptOwnList
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkStatic
import io.mockk.unmockkStatic
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Collections

/** A private bookmark's id never reaches a read relay, whatever happens to the list while a search is open. */
class VaultOwnEngagedTest {
    private val me = "c".repeat(64)
    private val secret = "2".repeat(64)
    private val own = "wss://own.example"
    private val read = "wss://read.example"

    /** Where decryptOwnList lives: the step that opens a list's private part. */
    private val opener = "com.nostrvault.service.NostrServiceMuteListKt"

    @After fun tearDown() = unmockkStatic(opener)

    private fun list(id: Char, at: Long, content: String, vararg public: String): JsonObject = buildJsonObject {
        put("id", id.toString().repeat(64)); put("pubkey", me); put("created_at", at); put("kind", BookmarkList.KIND)
        put("content", content); put("sig", "0".repeat(128))
        put("tags", buildJsonArray { public.forEach { add(buildJsonArray { add(JsonPrimitive("e")); add(JsonPrimitive(it)) }) } })
    }

    /**
     * Opens [opened], then runs the whole gathering. Before the read from the
     * account's relays, the list becomes [later] and is opened. Returns every place [secret]'s id was sent.
     */
    private fun placesAsked(opened: JsonObject, later: JsonObject): List<List<String>> = runBlocking {
        val config = mockk<ConfigStore>(relaxed = true)
        every { config.activeAccountHexPubkey } returns MutableStateFlow(me)
        every { config.config } returns MutableStateFlow(HavenConfig())
        val nostr = mockk<NostrService>(relaxed = true)
        every { nostr.configStore } returns config
        every { nostr.npubToHex(any()) } returns null
        coEvery { nostr.ownListRelays(any()) } returns listOf(own)
        var current = opened
        coEvery { nostr.queryRawEvents(any(), any(), any(), any(), any()) } answers {
            if ("[${BookmarkList.KIND}]" in firstArg<List<String>>().single()) listOf(current) else emptyList()
        }
        mockkStatic(opener)
        coEvery { nostr.decryptOwnList(any(), any(), any()) } answers { if (thirdArg<String>() == "sealed") """[["e","$secret"]]""" else "[]" }
        val feed = mockk<FeedService>(relaxed = true)
        every { feed.likedEventIds } returns MutableStateFlow(emptySet())
        every { feed.repostedEventIds } returns MutableStateFlow(emptySet())

        val service = BookmarkService(config, nostr)
        val asked = Collections.synchronizedList(mutableListOf<List<String>>())
        val sentOut = CompletableDeferred<Unit>()
        service.verify = { true }
        service.relays = { BookmarkService.Relays(listOf("ws://vault"), listOf(own), listOf(read)) }
        service.query = { filters, urls ->
            val filter = filters.single()
            if ("[${BookmarkList.KIND}]" in filter) {
                if (own in urls) { current = later; service.refresh(force = true); listOf(later) } else listOf(opened)
            } else {
                if (secret in filter) { asked += urls; if (own in urls) sentOut.complete(Unit) }
                emptyList()
            }
        }
        service.refresh(force = true)
        assertEquals("the private bookmark was opened", setOf<BookmarkList.Entry>(BookmarkList.Entry.Event(secret)), service.openedPrivate(me))

        val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
        try {
            VaultOwnEngaged(scope, nostr, feed, service).load()
            withTimeout(10_000) { sentOut.await() }
        } finally {
            scope.cancel()
        }
        asked.toList()
    }

    @Test
    fun aPrivateBookmarkRemovedWhileSearchingNeverReachesAReadRelay() {
        val asked = placesAsked(list('a', 1, "sealed"), later = list('b', 2, ""))
        assertTrue("asked $asked", asked.none { read in it })
        assertTrue("its own relays may be asked", listOf(own) in asked)
    }

    /** Another account's list is not kept open, so an old copy on this device can be all a search sees. */
    @Test
    fun aBookmarkAnOldListShowsAsPublicIsStillKnownToBePrivate() = runBlocking {
        val config = mockk<ConfigStore>(relaxed = true)
        val active = MutableStateFlow(me)
        every { config.activeAccountHexPubkey } returns active
        every { config.config } returns MutableStateFlow(HavenConfig())
        val nostr = mockk<NostrService>(relaxed = true)
        coEvery { nostr.ownListRelays(any()) } returns listOf(own)
        coEvery { nostr.queryRawEvents(any(), any(), any(), any(), any()) } returns listOf(list('b', 2, "sealed"))
        mockkStatic(opener)
        coEvery { nostr.decryptOwnList(any(), any(), any()) } returns """[["e","$secret"]]"""
        val service = BookmarkService(config, nostr)
        service.verify = { true }
        service.query = { _, _ -> listOf(list('a', 1, "", secret)) }
        service.refresh(force = true)
        active.value = "e".repeat(64)
        service.refresh(force = true)

        val saved = service.savedEntries(me, listOf("ws://vault"))
        val entry: BookmarkList.Entry = BookmarkList.Entry.Event(secret)
        assertEquals(listOf(entry), saved.entries)
        assertEquals(setOf(entry), saved.private)
    }
}
