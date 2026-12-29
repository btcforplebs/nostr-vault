package com.nostrvault.service

import android.util.Log
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.relay.HavenConfig
import com.nostrvault.service.BookmarkEdit.Change
import com.nostrvault.service.BookmarkEdit.Outcome
import com.nostrvault.service.shareportal.handlers.BookmarkShareTags
import io.mockk.coEvery
import io.mockk.coVerify
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkStatic
import io.mockk.unmockkAll
import io.mockk.verify
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.util.Base64
import java.util.Collections

/** A bookmark tap through the app's own service and publish path, with a stand-in signer and relay: no keys, nothing sent. */
@OptIn(ExperimentalCoroutinesApi::class)
class BookmarkChangeTest {
    private val me = "b".repeat(64)
    private val id = "a".repeat(64)
    private val other = "c".repeat(64)
    private val note = BookmarkList.Entry.Event(id)
    private val active = MutableStateFlow(me)
    private val nostr = mockk<NostrService>(relaxed = true)
    private val config = mockk<ConfigStore>(relaxed = true)
    private val published = Collections.synchronizedList(mutableListOf<NostrEvent>())
    private val logs = Collections.synchronizedList(mutableListOf<String>())
    /** What the account's relays hold. */
    @Volatile private var base: NostrEvent? = null
    @Volatile private var relaysTakeIt = true
    private var decrypt: (String, Boolean) -> String? = { t, _ -> open(t) }
    private var encrypt: (String, Boolean) -> String? = ::seal
    private lateinit var service: BookmarkService

    private fun seal(text: String, nip04: Boolean): String =
        Base64.getEncoder().encodeToString(text.toByteArray()) + if (nip04) "?iv=AA==" else ""
    private fun open(text: String): String? =
        runCatching { String(Base64.getDecoder().decode(text.substringBefore("?iv="))) }.getOrNull()
    private fun part(vararg ids: String, nip04: Boolean = false) = seal(BookmarkShareTags.json(ids.map { listOf("e", it) }), nip04)
    private fun list(at: Long, tags: List<List<String>> = emptyList(), content: String = "") =
        NostrEvent("%064d".format(at), me, at, 10003, tags, content, "s")

    @Before fun setUp() {
        Dispatchers.setMain(UnconfinedTestDispatcher())
        mockkStatic(
            "com.nostrvault.service.NostrServiceListPublishingKt", "com.nostrvault.service.NostrServiceMuteListKt",
            "com.nostrvault.service.NostrServiceSigningKt",
        )
        mockkStatic(Log::class)
        every { Log.w(any(), any<String>()) } answers { logs += arg<String>(1); 0 }
        every { Log.e(any(), any<String>()) } answers { logs += arg<String>(1); 0 }
        every { Log.d(any(), any()) } answers { logs += arg<String>(1); 0 }
        every { config.activeAccountHexPubkey } returns active
        every { config.config } returns MutableStateFlow(HavenConfig())
        every { nostr.configStore } returns config
        every { nostr.activeHexPubkey } returns me
        every { nostr.isReadOnlyAccount() } returns false
        every { nostr.forceOwnerFor(any()) } returns true
        coEvery { nostr.decryptOwnList(any(), any(), any(), any()) } answers { decrypt(arg(2), arg(3)) }
        coEvery { nostr.encryptOwnList(any(), any(), any()) } answers { encrypt(arg(2), arg(3)) }
        every { nostr.publishMergedList(any(), any(), any(), any(), any(), any(), any(), any(), any(), any()) } answers {
            val on = base
            val next = runBlocking { arg<suspend (NostrEvent?) -> Pair<List<List<String>>, String>?>(10)(on) }
            if (next == null) arg<(NostrEvent?) -> Unit>(8)(on) else {
                val event = list((on?.createdAt ?: 1_000) + 1, next.first, next.second)
                published += event
                if (relaysTakeIt) base = event
                arg<(NostrEvent) -> Unit>(7)(event)
            }
        }
        service = BookmarkService(config, nostr).apply { verify = { true }; behindWaitMs = 1 }
    }

    @After fun tearDown() {
        Dispatchers.resetMain()
        unmockkAll()
    }

    private fun tap(change: Change, entry: BookmarkList.Entry = note): Outcome = runBlocking {
        val done = CompletableDeferred<Outcome>()
        service.change(entry, change) { done.complete(it) }
        withTimeout(20_000) { done.await() }
    }

    private fun state(entry: BookmarkList.Entry = note) = service.menuState(service.list.value, service.privateSet.value, entry)
    private fun shownPrivate() = service.privateSet.value!!.also { assertEquals(service.list.value!!.id, it.first) }.second

    /** The page and the menus read the list and its private part from the service: both are the new ones when the tap is done. */
    @Test fun theListTheScreensReadFollowsEachChange() {
        assertEquals(Outcome.Saved, tap(Change.MAKE_PRIVATE))
        assertEquals(BookmarkList.MenuState.PRIVATELY, state())
        assertEquals(setOf(note), shownPrivate())
        assertTrue("never in the public tags", published.single().tags.isEmpty())

        assertEquals(Outcome.Saved, tap(Change.MAKE_PUBLIC))
        assertEquals(BookmarkList.MenuState.REMOVE, state())
        assertEquals(emptySet<BookmarkList.Entry>(), shownPrivate())
        assertEquals("a move is one signed list", 2, published.size)

        assertEquals(Outcome.Saved, tap(Change.MAKE_PRIVATE))
        assertEquals(Outcome.Saved, tap(Change.REMOVE_PRIVATE))
        assertEquals(BookmarkList.MenuState.ADD, state())
        assertEquals("[]", open(published.last().content))

        assertEquals(Outcome.Saved, tap(Change.ADD))
        assertEquals(BookmarkList.MenuState.REMOVE, state())
        assertEquals(Outcome.Saved, tap(Change.REMOVE))
        assertEquals(BookmarkList.MenuState.ADD, state())
        assertTrue(service.saving.value.isEmpty())
    }

    @Test fun anOlderEncryptionOpensAndStaysTheSame() {
        base = list(1_000, content = part(other, nip04 = true))
        assertEquals(Outcome.Saved, tap(Change.MAKE_PRIVATE))
        assertTrue(published.single().content.contains("?iv="))
        assertEquals(setOf(note, BookmarkList.Entry.Event(other)), shownPrivate())
    }

    @Test fun whenThePrivatePartCannotBeReadNothingIsSentAndItSaysSo() {
        base = list(1_000, listOf(listOf("e", other)), part(id))
        for (answer in listOf<(String, Boolean) -> String?>({ _, _ -> null }, { _, _ -> "" }, { _, _ -> "error" }, { _, _ -> error("gone") })) {
            decrypt = answer
            for (change in Change.entries - Change.REMOVE) {
                val out = tap(change)
                assertEquals("$change", Outcome.CannotOpen, out)
                assertTrue(out.failed && out.message(change).contains("couldn't be opened, so nothing was changed"))
            }
        }
        assertTrue(published.isEmpty())
    }

    @Test fun whenTheSignerCannotEncryptNothingIsSent() {
        encrypt = { text, _ -> text }
        assertEquals(Outcome.CannotSeal, tap(Change.MAKE_PRIVATE))
        assertTrue(published.isEmpty())
    }

    /** Bookmarked privately in another app since the menu was drawn: a plain Bookmark leaves it private and shows it so. */
    @Test fun aPlainBookmarkLeavesAPrivateOnePrivate() {
        base = list(1_000, content = part(id))
        val out = tap(Change.ADD)
        assertEquals(Outcome.AlreadyPrivate, out)
        assertFalse(out.failed)
        assertTrue(published.isEmpty())
        assertEquals(BookmarkList.MenuState.PRIVATELY, state())
    }

    @Test fun noMessageOrLogNamesTheBookmark() {
        val article = BookmarkList.Entry.Address("30023:$me:my-secret-post")
        val said = mutableListOf<String>()
        for (entry in listOf(note, article)) for (change in Change.entries) said += tap(change, entry).message(change)
        decrypt = { _, _ -> null }
        for (change in Change.entries) said += tap(change).message(change)
        for (text in said + logs) assertFalse(text, id in text || id.take(8) in text || "my-secret-post" in text)
    }

    @Test fun aReadOnlySignInChangesNothing() {
        every { nostr.isReadOnlyAccount() } returns true
        service.change(note, Change.MAKE_PRIVATE) { error("ran") }
        Thread.sleep(100)
        assertTrue(published.isEmpty() && service.saving.value.isEmpty())
    }

    /** Taps on different notes one after another, before the first is done: each builds on the last. */
    @Test fun quickTapsAllStay() = runBlocking {
        val entries = (1..8).map { BookmarkList.Entry.Event("%064x".format(it)) }
        val done = entries.map { CompletableDeferred<Outcome>() }
        entries.forEachIndexed { i, e -> service.change(e, if (i % 2 == 0) Change.MAKE_PRIVATE else Change.ADD) { done[i].complete(it) } }
        withTimeout(20_000) { done.forEach { assertEquals(Outcome.Saved, it.await()) } }
        val last = base!!
        assertEquals(entries.toSet(), (BookmarkList.entries(last.tags) + BookmarkList.privateEntries(open(last.content)!!)).toSet())
    }

    /** The relays don't have the last change yet: building on what they hold would undo it. */
    @Test fun aChangeTheRelaysLackIsNeverUndone() {
        base = list(1_000)
        relaysTakeIt = false
        assertEquals(Outcome.Saved, tap(Change.MAKE_PRIVATE))
        val out = tap(Change.ADD, BookmarkList.Entry.Event(other))
        assertEquals(Outcome.RelaysBehind, out)
        assertTrue(out.failed)
        assertEquals("nothing built on the old one", 1, published.size)
        verify { nostr.postEvent(published.single(), any()) }
        assertEquals("still shown", BookmarkList.MenuState.PRIVATELY, state())
        relaysTakeIt = true
        base = published.single()
        assertEquals(Outcome.Saved, tap(Change.ADD, BookmarkList.Entry.Event(other)))
        assertEquals(BookmarkList.MenuState.PRIVATELY, state())
    }

    /** Amber's approval screen may open for a tap, and never for a list just read. */
    @Test fun onlyATapMayAskTheSigner() {
        base = list(1_000, content = part(other))
        tap(Change.MAKE_PRIVATE)
        coVerify(atLeast = 1) { nostr.decryptOwnList(any(), any(), any(), true) }
        coVerify(exactly = 0) { nostr.decryptOwnList(any(), any(), any(), false) }
    }

    /** A page still looking up a bookmark when it is removed must not send its id to a read relay. */
    @Test fun aJustRemovedPrivateBookmarkIsStillLookedUpPrivately() = runBlocking {
        tap(Change.MAKE_PRIVATE)
        tap(Change.REMOVE_PRIVATE)
        val asked = mutableListOf<List<String>>()
        service.relays = { BookmarkService.Relays(listOf("ws://vault"), listOf("wss://own"), listOf("wss://read")) }
        service.query = { _, urls -> asked += urls; emptyList() }
        service.events(listOf(note))
        assertEquals(listOf(listOf("ws://vault"), listOf("wss://own")), asked)
        tap(Change.ADD)
        asked.clear()
        service.events(listOf(note))
        assertTrue("public now: asked everywhere", asked.any { "wss://read" in it })
    }

    @Test fun anotherAccountsListIsNotShown() {
        coEvery { nostr.encryptOwnList(any(), any(), any()) } answers { active.value = other; encrypt(arg(2), arg(3)) }
        tap(Change.MAKE_PRIVATE)
        assertEquals(null, service.list.value)
    }
}
