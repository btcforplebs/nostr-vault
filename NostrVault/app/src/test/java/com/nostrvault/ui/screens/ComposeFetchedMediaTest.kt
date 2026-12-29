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
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** Media the composer has to fetch or upload first: nothing is left out of the post, and no private link gets in. */
@OptIn(ExperimentalCoroutinesApi::class)
class ComposeFetchedMediaTest {
    @get:Rule val tmp = TemporaryFolder()

    private val pending = mockk<PendingPostManager>(relaxed = true)
    private val nostr = mockk<NostrService>(relaxed = true)
    private val me = com.nostrvault.data.model.PostingAccount.Lock("npub1me", "f".repeat(64))
    private val uris = (1..4).map { n -> mockk<Uri>(relaxed = true).also { every { it.toString() } returns "content://pick/$n" } }
    private val context = mockk<Context>(relaxed = true)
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
        io.mockk.mockkStatic(Uri::class)
        every { Uri.fromFile(any()) } returns uris[0]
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
        io.mockk.unmockkStatic(Uri::class)
    }

    private fun viewModel(): ComposeNoteViewModel {
        val config = mockk<ConfigStore>(relaxed = true)
        every { config.config } returns MutableStateFlow(HavenConfig())
        every { config.activeAccountHexPubkey } returns MutableStateFlow("f".repeat(64))
        val drafts = mockk<DraftService>(relaxed = true)
        every { drafts.drafts } returns MutableStateFlow(emptyList<Draft>())
        val resolver = mockk<ContentResolver>(relaxed = true)
        every { resolver.getType(any()) } returns "image/jpeg"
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

    private fun item(url: String, onPhone: Boolean) = BlossomMediaItem(
        sha256 = "ab".repeat(32), displayUrl = url, localFile = if (onPhone) tmp.newFile("${"ab".repeat(32)}.jpg") else null,
        mimeType = "image/jpeg", size = 4, uploaded = null, lastModified = null, isLocal = onPhone,
    )

    @Test fun `a vault file only this phone has is uploaded, not linked`() {
        val vm = viewModel()
        vm.addBlossomMedia(item("http://127.0.0.1:3355/${"ab".repeat(32)}.jpg", onPhone = true))
        idle()
        assertNull(vm.attachments.value.single().hostedUrl)
    }

    @Test fun `one on a media server keeps its link`() {
        val vm = viewModel()
        val url = "https://two.example/${"ab".repeat(32)}"
        vm.addBlossomMedia(item(url, onPhone = true))
        assertEquals(url, vm.attachments.value.single().hostedUrl)
    }

    @Test fun `one that is nowhere to be read says so`() {
        val vm = viewModel()
        vm.addBlossomMedia(item("http://127.0.0.1:3355/${"ab".repeat(32)}.jpg", onPhone = false))
        assertTrue(vm.attachments.value.isEmpty())
        assertEquals(com.nostrvault.ui.screens.groups.GroupMediaSender.DEVICE_ONLY, vm.error.value)
    }

    @Test fun `Post waits for a pasted link that is still downloading`() {
        val server = okhttp3.mockwebserver.MockWebServer()
        server.enqueue(okhttp3.mockwebserver.MockResponse().setBody("jpeg").setHeader("Content-Type", "image/jpeg").setHeadersDelay(500, java.util.concurrent.TimeUnit.MILLISECONDS))
        server.start(java.net.InetAddress.getByName("127.0.0.1"), 0)
        try {
            val clip = mockk<android.content.ClipData>(relaxed = true) {
                every { itemCount } returns 1
                every { getItemAt(0) } returns mockk(relaxed = true) {
                    every { uri } returns null
                    every { text } returns "http://127.0.0.1:${server.port}/a.jpg"
                }
            }
            every { context.getSystemService(Context.CLIPBOARD_SERVICE) } returns
                mockk<android.content.ClipboardManager>(relaxed = true) { every { primaryClip } returns clip }
            val vm = viewModel()
            vm.setContent("look")
            vm.handlePasteFromClipboard()
            idle()
            assertTrue(vm.isFetchingGif.value)
            vm.publish {}
            idle()
            assertFalse("posted without it", vm.isPublishing.value)
            assertNull(signed)
            val until = System.currentTimeMillis() + 5_000
            while (vm.isFetchingGif.value && System.currentTimeMillis() < until) { Thread.sleep(20); idle() }
            assertEquals(1, vm.attachments.value.size)
        } finally {
            server.shutdown()
        }
    }
}
