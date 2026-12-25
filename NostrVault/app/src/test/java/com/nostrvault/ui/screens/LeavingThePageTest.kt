package com.nostrvault.ui.screens

import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelStore
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.relay.HavenConfig
import com.nostrvault.relay.RelayForegroundService
import com.nostrvault.service.BlossomService
import com.nostrvault.service.BroadcastTally
import com.nostrvault.service.NostrEvent
import com.nostrvault.service.NostrService
import com.nostrvault.service.deleteOwnEvents
import com.nostrvault.service.deleted.DeletedPost
import com.nostrvault.service.deleted.DeletedPostsStore
import com.nostrvault.ui.components.FeedMediaMirrorViewModel
import com.nostrvault.ui.notification.NotificationManager
import com.nostrvault.ui.screens.profile.profileDeleteItem
import com.nostrvault.ui.screens.settings.AdvancedSettingsViewModel
import com.nostrvault.ui.screens.settings.RecentlyDeletedSettingsViewModel
import com.nostrvault.ui.screens.settings.listbackup.ListMergeSaving
import com.nostrvault.widget.WidgetPublisher
import io.mockk.coEvery
import io.mockk.coVerify
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.mockkStatic
import io.mockk.unmockkObject
import io.mockk.unmockkStatic
import io.mockk.verify
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/** What a tap started goes on to its end when the person presses Back meanwhile. */
@OptIn(ExperimentalCoroutinesApi::class)
class LeavingThePageTest {

    private val sha = "c".repeat(64)
    private val me = "a".repeat(64)
    private val notifications = mockk<NotificationManager>(relaxed = true)
    private val item = profileDeleteItem(sha, "https://cdn.elsewhere.example/$sha.jpg")

    @Before fun setUp() = Dispatchers.setMain(UnconfinedTestDispatcher())
    @After fun tearDown() = Dispatchers.resetMain()

    /** Your posts being deleted; the file must follow once they are. */
    private fun deletingPosts(run: (NostrService, CompletableDeferred<Int>) -> Unit) {
        mockkStatic(DELETES)
        try {
            val posts = CompletableDeferred<Int>()
            val nostr = mockk<NostrService>(relaxed = true)
            coEvery { nostr.deleteOwnEvents(any()) } coAnswers { posts.await() }
            run(nostr, posts)
        } finally {
            unmockkStatic(DELETES)
        }
    }

    private companion object { const val DELETES = "com.nostrvault.service.NostrServiceDeletionKt" }

    /** Back: Android clears the page's view model. */
    private fun leave(vm: ViewModel) = ViewModelStore().apply { put("page", vm) }.clear()

    private fun blossom() = mockk<BlossomService>(relaxed = true).also {
        coEvery { it.deleteFromServers(any(), any(), any(), any()) } returns
            BlossomService.MirrorDeleteResult(deleted = listOf("https://cdn.elsewhere.example"))
        coEvery { it.deleteFromLocal(any()) } returns true
    }

    // ── Delete everywhere ───────────────────────────────────────

    @Test fun `delete everywhere deletes the file too when the viewer is closed after the posts`() = deletingPosts { nostr, posts ->
        val blossom = blossom()
        val vm = MediaViewerViewModel(mockk(relaxed = true), notifications, blossom, mockk(relaxed = true), nostr, mockk(relaxed = true))
        var closed = false
        vm.deleteEverywhere(item, deletePosts = true) { closed = true }
        leave(vm)
        posts.complete(1)
        coVerify(timeout = 2_000) { blossom.deleteFromServers(sha, any(), any(), any()) }
        coVerify(timeout = 2_000) { blossom.deleteFromLocal(sha) }
        verify(timeout = 2_000) { notifications.showToast("Deleted everywhere", any()) }
        assertFalse("the page that is gone must not go Back again", closed)
    }

    @Test fun `the feed viewer's delete everywhere goes on too`() = deletingPosts { nostr, posts ->
        val blossom = blossom()
        val vm = FeedMediaMirrorViewModel(blossom, mockk(relaxed = true), mockk(relaxed = true), nostr, notifications, mockk(relaxed = true))
        var closed = false
        vm.delete(item.displayUrl, DeleteScope.EVERYWHERE, deletePosts = true, onDone = { closed = true }, onAllGone = { closed = true })
        leave(vm)
        posts.complete(1)
        verify(timeout = 2_000) { notifications.showToast("Deleted everywhere", any()) }
        coVerify { blossom.deleteFromLocal(sha) }
        assertFalse(closed)
    }

    // ── Un-delete ───────────────────────────────────────────────

    @Test fun `un-delete drops its copy after Back, and a second page can't post it twice`() {
        val dir = Files.createTempDirectory("deleted-posts").toFile()
        try {
            val store = DeletedPostsStore(File(dir, "store"))
            val post = DeletedPost("1".repeat(64), me, 1_700_000_000L, 1, emptyList(), "hello", "f".repeat(128), System.currentTimeMillis())
            store.save(post)
            val answers = mutableListOf<(BroadcastTally.Outcome) -> Unit>()
            val nostr = mockk<NostrService>(relaxed = true) {
                every { activeHexPubkey } returns me
                coEvery { signEventAsync(any(), any(), any(), any(), any(), any(), any(), any()) } returns
                    NostrEvent("2".repeat(64), me, 1_800_000_000L, 1, emptyList(), "hello", "f".repeat(128))
                every { postEvent(any(), any()) } answers { answers += secondArg<(BroadcastTally.Outcome) -> Unit>() }
            }
            val config = mockk<ConfigStore>(relaxed = true) { every { activeAccountHexPubkey } returns MutableStateFlow(me) }
            fun page() = RecentlyDeletedSettingsViewModel(store, nostr, mockk(relaxed = true), config)
            val first = page()
            first.undelete(post)
            leave(first)
            page().undelete(post)
            assertEquals("posted once", 1, answers.size)
            answers.forEach { it(BroadcastTally.Outcome.ACCEPTED) }
            assertEquals(emptyList<DeletedPost>(), store.posts(me))
        } finally {
            dir.deleteRecursively()
        }
    }

    // ── Factory Reset, external relay ───────────────────────────

    private fun advanced(config: ConfigStore) = AdvancedSettingsViewModel(config, mockk(relaxed = true), notifications, mockk(relaxed = true))

    private fun config() = mockk<ConfigStore>(relaxed = true) { every { config } returns MutableStateFlow(HavenConfig()) }

    @Test fun `factory reset restarts the app after Back`() {
        mockkObject(WidgetPublisher)
        try {
            coEvery { WidgetPublisher.redraw(any()) } returns Unit
            val wipe = CompletableDeferred<Unit>()
            val config = config()
            coEvery { config.resetApp() } coAnswers { wipe.await() }
            val vm = advanced(config)
            var restarted = false
            vm.factoryReset { restarted = true }
            leave(vm)
            wipe.complete(Unit)
            assertTrue(restarted)
        } finally {
            unmockkObject(WidgetPublisher)
        }
    }

    @Test fun `switching to an external relay waits for the engine to close its databases`() {
        val closing = CountDownLatch(1)
        val stop = RelayForegroundService.stopper.stopAsync { closing.await(5, TimeUnit.SECONDS) }
        val done = CountDownLatch(1)
        advanced(config()).applyExternalRelay(true, "ws://127.0.0.1:4869", "") { done.countDown() }
        assertFalse("still closing", done.await(300, TimeUnit.MILLISECONDS))
        closing.countDown()
        assertTrue(done.await(3, TimeUnit.SECONDS))
        assertTrue(stop.isCompleted)
    }

    // ── Merge + save ────────────────────────────────────────────

    @Test fun `a merge save ends after Back and says what went wrong`() {
        val said = mutableListOf<String>()
        val saving = ListMergeSaving { said += it }
        val page = CoroutineScope(Dispatchers.Main + Job())
        val signer = CompletableDeferred<String?>()
        var saves = 0
        saving.start(page) { saves++; signer.await() }
        saving.start(page) { saves++; null }
        assertTrue(saving.busy)
        page.cancel()
        assertTrue("still saving", saving.busy)
        signer.complete("Your signer didn't answer.")
        assertFalse(saving.busy)
        assertEquals(1, saves)
        assertEquals(listOf("Your signer didn't answer."), said)
    }

    @Test fun `while the page is open a failed save is said there only`() {
        val said = mutableListOf<String>()
        val saving = ListMergeSaving { said += it }
        saving.start(CoroutineScope(Dispatchers.Main + Job())) { "Not saved." }
        assertEquals("Not saved.", saving.problem)
        assertEquals(emptyList<String>(), said)
    }
}
