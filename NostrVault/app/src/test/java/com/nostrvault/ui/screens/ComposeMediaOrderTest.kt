package com.nostrvault.ui.screens

import android.content.ContentResolver
import android.content.Context
import android.net.Uri
import androidx.lifecycle.SavedStateHandle
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.Draft
import com.nostrvault.data.model.QueuedMediaPost
import com.nostrvault.relay.HavenConfig
import com.nostrvault.service.DraftService
import com.nostrvault.service.NostrEvent
import com.nostrvault.service.NostrService
import com.nostrvault.service.PendingPostManager
import com.nostrvault.service.isReadOnlyAccount
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestCoroutineScheduler
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import androidx.compose.ui.unit.dp
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/**
 * The media organizer's order rule, end to end through the real
 * ComposeNoteViewModel: the strip shows the post order, and the post order
 * is the strip (plan NV_MEDIA_UPLOADER_PLAN_2026_12_10 §2). Each picked
 * photo uploads to its own link (https://m.example/<n>.jpg, n = pick order).
 */
@OptIn(ExperimentalCoroutinesApi::class)
class ComposeMediaOrderTest {
    @get:Rule val tmp = TemporaryFolder()

    private val pending = mockk<PendingPostManager>(relaxed = true)
    private val nostr = mockk<NostrService>(relaxed = true)
    private val me = com.nostrvault.data.model.PostingAccount.Lock("npub1me", "f".repeat(64))
    private val uris = (1..4).map { n -> mockk<Uri>(relaxed = true).also { every { it.toString() } returns "content://pick/$n" } }
    private var signed: NostrEvent? = null
    // Main runs only when the test says, on the test thread, one task at a time,
    // as the real main thread does: uploads land on IO threads and hand their
    // placement to Main, and an unconfined Main raced them against each other.
    private val main = TestCoroutineScheduler()
    private fun idle() = main.advanceUntilIdle()

    private fun url(n: Int) = "https://m.example/$n.jpg"

    @Before fun setUp() {
        Dispatchers.setMain(StandardTestDispatcher(main))
        io.mockk.mockkStatic("com.nostrvault.service.NostrServiceSigningKt")
        every { nostr.profiles } returns MutableStateFlow(emptyMap())
        every { nostr.serverLists } returns MutableStateFlow(emptyMap())
        every { nostr.outboxRelays } returns MutableStateFlow(emptyMap())
        coEvery { nostr.signEventAsync(any(), any(), any(), any(), any(), any(), any(), any()) } answers {
            NostrEvent("e".repeat(64), "f".repeat(64), 1_793_000_000, firstArg<Int>(), thirdArg(), secondArg(), "s").also { signed = it }
        }
        every { pending.isSending(any()) } returns false
        every { nostr.lockPostingAccount() } returns me
        every { nostr.isReadOnlyAccount() } returns false
        every { pending.launchSend(any(), any()) } answers {
            runBlocking { secondArg<suspend CoroutineScope.() -> Unit>()() }
            mockk<Job>(relaxed = true)
        }
    }

    @After fun tearDown() {
        Dispatchers.resetMain()
        io.mockk.unmockkStatic("com.nostrvault.service.NostrServiceSigningKt")
    }

    private fun viewModel(): ComposeNoteViewModel {
        val config = mockk<ConfigStore>(relaxed = true)
        every { config.config } returns MutableStateFlow(HavenConfig())
        every { config.activeAccountHexPubkey } returns MutableStateFlow("f".repeat(64))
        val drafts = mockk<DraftService>(relaxed = true)
        every { drafts.drafts } returns MutableStateFlow(emptyList<Draft>())
        val resolver = mockk<ContentResolver>(relaxed = true)
        every { resolver.getType(any()) } returns "image/jpeg"
        val context = mockk<Context>(relaxed = true)
        every { context.contentResolver } returns resolver
        every { context.cacheDir } returns tmp.root
        return ComposeNoteViewModel(
            nostrService = nostr,
            feedService = mockk(relaxed = true),
            pendingPostManager = pending,
            draftService = drafts,
            blossomService = mockk(relaxed = true),
            configStore = config,
            mediaPostQueue = mockk(relaxed = true),
            notificationManager = mockk(relaxed = true),
            blossomPickerMedia = mockk(relaxed = true),
            emojiPalette = mockk<com.nostrvault.data.local.EmojiPaletteStore>(relaxed = true).also {
                every { it.state } returns MutableStateFlow(com.nostrvault.data.local.EmojiPalette.State())
            },
            emojiList = mockk<com.nostrvault.service.EmojiListRepository>(relaxed = true).also {
                every { it.library } returns MutableStateFlow(com.nostrvault.service.EmojiListRepository.Library())
            },
            context = context,
            savedStateHandle = SavedStateHandle(),
        ).apply {
            uploadSend = { a, _, signAs, _ ->
                val n = uris.indexOf(a.uri) + 1
                ComposeNoteUpload.Done(
                    QueuedMediaPost.Media(sha256 = "$n".repeat(64), mimeType = "image/jpeg", url = url(n)),
                    preExisting = false, signer = signAs.hex,
                )
            }
        }
    }

    /** Which pick each strip tile is, in strip order. */
    private fun ComposeNoteViewModel.strip() = attachments.value.map { uris.indexOf(it.uri) + 1 }

    private fun ComposeNoteViewModel.awaitUploads() {
        idle()
        runBlocking { uploads.await(attachments.value, me) }
        idle()
    }

    private fun ComposeNoteViewModel.post(): NostrEvent {
        signed = null
        idle()
        publish { }
        idle()
        return checkNotNull(signed) { "nothing was signed: ${error.value}" }
    }

    private fun NostrEvent.imetaUrls() = tags.filter { it.firstOrNull() == "imeta" }
        .map { t -> t.first { it.startsWith("url ") }.removePrefix("url ") }

    /** Pick 3 into an empty box: the strip reads 1-2-3 and so does the note. */
    @Test fun pickThreeIntoAnEmptyBoxReadsOneTwoThree() {
        val vm = viewModel().also { idle() }
        vm.addAttachments(uris.take(3))
        vm.awaitUploads()
        assertEquals(listOf(1, 2, 3), vm.strip())
        val event = vm.post()
        assertEquals("${url(1)}\n${url(2)}\n${url(3)}", event.content.trim())
        assertEquals(listOf(url(1), url(2), url(3)), event.imetaUrls())
    }

    /** Pick 3 with the cursor inside the text: they land at that spot, still 1-2-3. */
    @Test fun pickThreeMidTextReadsOneTwoThree() {
        val vm = viewModel().also { idle() }
        vm.onContentChanged("Look here", 4)
        idle()
        vm.addAttachments(uris.take(3), caret = 4)
        vm.awaitUploads()
        assertEquals(listOf(1, 2, 3), vm.strip())
        val event = vm.post()
        assertEquals("Look\n${url(1)}\n${url(2)}\n${url(3)}\n here", event.content)
        assertEquals(listOf(url(1), url(2), url(3)), event.imetaUrls())
    }

    /** The §3 check in a test: pick 3, drag the last to the front, post: 3, 1, 2 in text and imeta. */
    @Test fun dragTheLastToTheFrontPostsInThatOrder() {
        val vm = viewModel().also { idle() }
        vm.addAttachments(uris.take(3))
        vm.awaitUploads()
        vm.moveAttachment(2, 0)
        idle()
        assertEquals(listOf(3, 1, 2), vm.strip())
        val event = vm.post()
        assertEquals("${url(3)}\n${url(1)}\n${url(2)}", event.content.trim())
        assertEquals(listOf(url(3), url(1), url(2)), event.imetaUrls())
    }

    /** Placed mid-text, then reordered: the text and imeta both follow the strip. */
    @Test fun midTextReorderPostsInStripOrder() {
        val vm = viewModel().also { idle() }
        vm.onContentChanged("Look here", 4)
        idle()
        vm.addAttachments(uris.take(3), caret = 4)
        vm.awaitUploads()
        assertEquals("Look\n${url(1)}\n${url(2)}\n${url(3)}\n here", vm.content.value)
        vm.moveAttachment(0, 2)
        idle()
        assertEquals("Look\n${url(2)}\n${url(3)}\n${url(1)}\n here", vm.content.value)
        assertEquals(listOf(2, 3, 1), vm.strip())
        val event = vm.post()
        assertEquals("Look\n${url(2)}\n${url(3)}\n${url(1)}\n here", event.content)
        assertEquals(listOf(url(2), url(3), url(1)), event.imetaUrls())
    }

    /** Cut and paste in the editor moved a link: the strip re-sorts to the text. */
    @Test fun editingTheTextResortsTheStrip() {
        val vm = viewModel().also { idle() }
        vm.onContentChanged("a b", 1)
        idle()
        vm.addAttachments(uris.take(2), caret = 1)
        vm.awaitUploads()
        assertEquals("a\n${url(1)}\n${url(2)}\n b", vm.content.value)
        vm.onContentChanged("a\n${url(2)}\n${url(1)}\n b", 0)
        idle()
        assertEquals(listOf(2, 1), vm.strip())
    }

    /** No move while Post waits on the uploads. */
    @Test fun noMoveWhilePublishing() {
        val vm = viewModel().also { idle() }
        vm.addAttachments(uris.take(2))
        vm.awaitUploads()
        val field = ComposeNoteViewModel::class.java.getDeclaredField("_isPublishing").apply { isAccessible = true }
        @Suppress("UNCHECKED_CAST")
        (field.get(vm) as MutableStateFlow<Boolean>).value = true
        vm.moveAttachment(1, 0)
        idle()
        assertEquals(listOf(1, 2), vm.strip())
    }

    /** A drag lands on the nearest slot, never past either end. */
    @Test fun dragLandsOnTheNearestSlot() {
        assertEquals(0, dragTarget(from = 2, offsetPx = -230f, stepPx = 120f, count = 3))
        assertEquals(1, dragTarget(from = 2, offsetPx = -70f, stepPx = 120f, count = 3))
        assertEquals(2, dragTarget(from = 2, offsetPx = -50f, stepPx = 120f, count = 3))
        assertEquals(2, dragTarget(from = 0, offsetPx = 9_000f, stepPx = 120f, count = 3))
    }

    /** Four tiles fit a phone's row without scrolling; a tablet gets 112 dp. */
    @Test fun fourTilesFitAPhone() {
        val phone = organizerTileSize(379.dp)
        assertEquals(true, phone * 4 + 8.dp * 3 <= 379.dp)
        assertEquals(112.dp, organizerTileSize(800.dp))
    }
}
