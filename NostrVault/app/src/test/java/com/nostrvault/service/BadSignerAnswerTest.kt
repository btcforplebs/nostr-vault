package com.nostrvault.service

import android.content.Context
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.podcast.PodcastSubscription
import com.nostrvault.data.podcast.PodcastSubscriptionStore
import com.nostrvault.relay.HavenConfig
import com.nostrvault.service.groups.FakePrefs
import com.nostrvault.service.shareportal.handlers.BookmarkShareHandler.Outcome
import com.nostrvault.service.shareportal.handlers.BookmarkShareTags
import com.nostrvault.ui.notification.NotificationManager
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkStatic
import io.mockk.unmockkAll
import io.mockk.verify
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.util.Base64

/**
 * A signer that answers a decrypt with nothing, an error text or garbage, or an encrypt with something that isn't the
 * ciphertext asked for: the 50 private entries of the bookmarks (10003) and podcasts (10054) lists are never written
 * over. Through the app's own save paths, with stand-in ciphers and no keys. Apple twin: BlankDecryptTests.swift.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class BadSignerAnswerTest {
    private val me = "b".repeat(64)
    private val nostr = mockk<NostrService>(relaxed = true)
    private val notifications = mockk<NotificationManager>(relaxed = true)
    private val published = mutableListOf<Pair<List<List<String>>, String>>()
    private var base: NostrEvent? = null
    private var decrypt: (String, Boolean) -> String? = { text, _ -> open(text) }
    private var encrypt: (String, Boolean) -> String? = ::seal

    private fun seal(text: String, nip04: Boolean): String =
        Base64.getEncoder().encodeToString(text.toByteArray()) + if (nip04) "?iv=AA==" else ""
    private fun open(text: String): String? =
        runCatching { String(Base64.getDecoder().decode(text.substringBefore("?iv="))) }.getOrNull()

    private val links = (1..50).map { listOf("r", "https://x.example/$it") }
    private val shows = (1..50).map { listOf("url", "https://x.example/$it.xml") }
    private fun list(kind: Int, content: String, tags: List<List<String>> = emptyList()) =
        NostrEvent("1".repeat(64), me, 1_000, kind, tags, content, "s")

    private val badDecrypts = listOf<Pair<String, (String, Boolean) -> String?>>(
        "nothing" to { _, _ -> "" }, "blank" to { _, _ -> " \n" }, "no answer" to { _, _ -> null },
        "an error text" to { _, _ -> "error: denied" }, "garbage" to { _, _ -> "\u0000\u0007{]" },
        "half a list" to { _, _ -> """[["r","https://x.example/1"],7]""" },
        "a throw" to { _, _ -> error("signer went away") },
    )
    private val badEncrypts = listOf<Pair<String, (String, Boolean) -> String?>>(
        "nothing" to { _, _ -> "" }, "blank" to { _, _ -> " \n" }, "no answer" to { _, _ -> null },
        "an error text" to { _, _ -> "error: denied" }, "an error text with ?iv=" to { _, _ -> "error?iv=denied" },
        "the plaintext" to { text, _ -> text },
        "other tags" to { _, nip04 -> seal("""[["p","aa"]]""", nip04) },
        "the other scheme" to { text, nip04 -> seal(text, !nip04) },
        "a throw" to { _, _ -> error("signer went away") },
    )

    @Before fun setUp() {
        Dispatchers.setMain(UnconfinedTestDispatcher())
        mockkStatic(
            "com.nostrvault.service.NostrServiceListPublishingKt", "com.nostrvault.service.NostrServiceMuteListKt",
            "com.nostrvault.service.NostrServiceSigningKt",
        )
        every { nostr.activeHexPubkey } returns me
        every { nostr.isReadOnlyAccount() } returns false
        coEvery { nostr.lookupNewestReplaceable(any(), any(), any(), any(), any()) } returns NostrService.ReplaceableLookup(null, 0, 0)
        coEvery { nostr.decryptOwnList(any(), any(), any()) } answers { decrypt(arg(2), arg(3)) }
        coEvery { nostr.encryptOwnList(any(), any(), any()) } answers { encrypt(arg(2), arg(3)) }
        every { nostr.publishMergedList(any(), any(), any(), any(), any(), any(), any(), any(), any(), any()) } answers {
            val build = arg<suspend (NostrEvent?) -> Pair<List<List<String>>, String>?>(10)
            val next = runBlocking { build(base) }
            if (next == null) arg<(NostrEvent?) -> Unit>(8)(base) else {
                published += next
                arg<(NostrEvent) -> Unit>(7)(list(arg(1), next.second, next.first))
            }
        }
    }

    @After fun tearDown() {
        Dispatchers.resetMain()
        unmockkAll()
    }

    private fun save(privately: Boolean = true) =
        runBlocking { nostr.publishSharedBookmarkImpl("https://new.example/", privately, me, false) }

    private fun subscribe() {
        val context = mockk<Context>(relaxed = true)
        every { context.getSharedPreferences(any(), any()) } returns FakePrefs()
        val config = mockk<ConfigStore>(relaxed = true)
        every { config.config } returns MutableStateFlow(HavenConfig())
        val store = PodcastSubscriptionStore(context, nostr, config, notifications)
        runBlocking { store.refresh() }
        store.subscribe(PodcastSubscription.Feed("https://new.example/f"))
    }

    @Test fun aBadDecryptAnswerPublishesNoBookmarks() {
        for ((name, answer) in badDecrypts) for (nip04 in listOf(false, true)) for (privately in listOf(true, false)) {
            base = list(10003, seal(BookmarkShareTags.json(links), nip04))
            decrypt = answer
            val out = save(privately)
            assertTrue("$name nip04=$nip04 private=$privately published ${published.firstOrNull()}", published.isEmpty())
            assertTrue("$name: says it couldn't be opened, not $out", (out as Outcome.Failed).why!!.contains("couldn't be opened"))
        }
    }

    @Test fun aBadEncryptAnswerPublishesNoBookmarks() {
        val echo: (String, Boolean) -> String? = { text, _ -> if (text.startsWith("[")) text else open(text) }
        for (opener in listOf<(String, Boolean) -> String?>({ text, _ -> open(text) }, echo)) {
            for ((name, answer) in badEncrypts) for (nip04 in listOf(false, true)) {
                base = list(10003, seal(BookmarkShareTags.json(links), nip04))
                decrypt = opener
                encrypt = answer
                val out = save()
                assertTrue("$name nip04=$nip04 published ${published.firstOrNull()}", published.isEmpty())
                assertTrue("$name: $out", (out as Outcome.Failed).why!!.contains("couldn't encrypt"))
            }
        }
    }

    @Test fun aNormalPrivateSaveKeepsAll50InTheirScheme() {
        for (nip04 in listOf(false, true)) {
            published.clear()
            base = list(10003, seal(BookmarkShareTags.json(links), nip04), listOf(listOf("e", "aa")))
            assertEquals(Outcome.Saved(true), save())
            val (tags, content) = published.single()
            assertEquals(listOf(listOf("e", "aa")), tags)
            assertEquals(nip04, content.contains("?iv="))
            assertEquals(links + listOf(listOf("r", "https://new.example/")), BookmarkShareTags.privateTags(open(content)!!))
        }
    }

    @Test fun aPublicSaveSendsThePrivatePartBackAsItWas() {
        val content = seal(BookmarkShareTags.json(links), false)
        base = list(10003, content)
        assertEquals(Outcome.Saved(false), save(privately = false))
        assertEquals(listOf(listOf("r", "https://new.example/")) to content, published.single())
    }

    @Test fun theFirstPrivateBookmarkIsSaved() {
        assertEquals(Outcome.Saved(true), save())
        assertEquals("""[["r","https://new.example/"]]""", open(published.single().second))
    }

    @Test fun aBadDecryptAnswerPublishesNoPodcasts() {
        for ((name, answer) in badDecrypts) for (nip04 in listOf(false, true)) {
            base = list(10054, seal(BookmarkShareTags.json(shows), nip04))
            decrypt = answer
            subscribe()
            assertTrue("$name nip04=$nip04 published ${published.firstOrNull()}", published.isEmpty())
        }
        verify(exactly = badDecrypts.size * 2) {
            notifications.showError("Shows not saved: your private list couldn't be opened on this device")
        }
    }

    /** Worse than a signer that stays broken: the new part then opens again, so it looks right and goes out. */
    @Test fun oneBlankAnswerBeforeTheSignerWorksPublishesNothing() {
        for (privately in listOf(true, false)) {
            base = list(10003, seal(BookmarkShareTags.json(links), false))
            var asked = 0
            decrypt = { text, _ -> if (asked++ == 0) "" else open(text) }
            save(privately)
            assertTrue("bookmarks published ${published.firstOrNull()}", published.isEmpty())
        }
        base = list(10054, seal(BookmarkShareTags.json(shows), false))
        var asked = 0
        decrypt = { text, _ -> if (asked++ == 0) "" else open(text) }
        subscribe()
        assertTrue("podcasts published ${published.firstOrNull()}", published.isEmpty())
    }

    @Test fun aBadEncryptAnswerPublishesNoPodcasts() {
        for ((name, answer) in badEncrypts) {
            base = list(10054, seal(BookmarkShareTags.json(shows), false))
            // Opens anything: also a signer that echoes both ways.
            decrypt = { text, _ -> if (text.startsWith("[")) text else open(text) }
            encrypt = answer
            subscribe()
            assertTrue("$name published ${published.firstOrNull()}", published.isEmpty())
        }
    }

    @Test fun aNormalSubscribeKeepsAll50() {
        for (nip04 in listOf(false, true)) {
            published.clear()
            base = list(10054, seal(BookmarkShareTags.json(shows), nip04))
            subscribe()
            assertEquals(shows + listOf(listOf("url", "https://new.example/f")), BookmarkShareTags.privateTags(open(published.single().second)!!))
        }
    }
}
