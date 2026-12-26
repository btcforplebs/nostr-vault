package com.nostrvault.ui.screens

import android.content.ContentResolver
import android.content.Context
import android.graphics.Bitmap
import android.net.Uri
import androidx.lifecycle.SavedStateHandle
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.relay.HavenConfig
import com.nostrvault.service.BlossomService
import com.nostrvault.service.MediaCacheService
import com.nostrvault.service.NostrService
import com.nostrvault.service.media.uprightForJpeg
import com.nostrvault.ui.notification.NotificationManager
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkConstructor
import io.mockk.mockkStatic
import io.mockk.unmockkAll
import io.mockk.verify
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayInputStream
import java.io.File
import java.io.IOException

/** Small faults around a photo or video that was just picked. */
@OptIn(ExperimentalCoroutinesApi::class)
class PickedMediaFixesTest {
    @get:Rule val tmp = TemporaryFolder()

    @Before fun setUp() = Dispatchers.setMain(UnconfinedTestDispatcher())
    @After fun tearDown() { Dispatchers.resetMain(); unmockkAll() }

    private fun until(what: String, done: () -> Boolean) {
        val end = System.currentTimeMillis() + 5_000
        while (!done()) { assertTrue(what, System.currentTimeMillis() < end); Thread.sleep(20) }
    }

    @Test fun `a video that can't be read leaves the one already picked`() {
        val resolver = mockk<ContentResolver>(relaxed = true) { every { openInputStream(any()) } throws IOException("gone") }
        val vm = ModeComposeViewModel(
            mockk(relaxed = true), mockk(relaxed = true), mockk(relaxed = true), mockk(relaxed = true), mockk(relaxed = true),
            mockk(relaxed = true) { every { activeAccountHexPubkey } returns MutableStateFlow("alice") },
            com.nostrvault.ui.screens.ComposerDraftStore(File(tmp.root, "drafts")),
            mockk(relaxed = true) { every { contentResolver } returns resolver; every { cacheDir } returns tmp.root },
            SavedStateHandle(mapOf("kind" to "divine")),
        )
        val first = PickedClip(tmp.newFile("first.mp4"), mockk(relaxed = true), 9, 16, 3.0, "video/mp4")
        ModeComposeViewModel::class.java.getDeclaredField("_clip").apply { isAccessible = true }
            .let { @Suppress("UNCHECKED_CAST") (it.get(vm) as MutableStateFlow<PickedClip?>) }.value = first
        vm.loadClip(mockk(relaxed = true))
        until("still busy") { !vm.busy.value }
        assertEquals("Couldn't read that video.", vm.error.value)
        assertSame(first, vm.clip.value)
        assertTrue("its file is still there to post", first.file.exists())
    }

    @Test fun `an upload that was saved nowhere is not a success`() {
        val lane = mockk<NotificationManager>(relaxed = true) { every { addUpload(any()) } returns "u" }
        val blossom = mockk<BlossomService>(relaxed = true) {
            every { localBlossomURL() } returns "http://127.0.0.1:3355"
            coEvery { uploadAndMirror(any<File>(), any(), any(), any(), any(), any(), any()) } returns null
        }
        val vm = com.nostrvault.ui.screens.MediaGalleryViewModel(
            mockk<ConfigStore>(relaxed = true) { every { config } returns MutableStateFlow(HavenConfig()) },
            mockk<NostrService>(relaxed = true), mockk(relaxed = true),
            mockk<MediaCacheService>(relaxed = true) { every { cacheDirectory } returns tmp.root },
            blossom, lane, mockk(relaxed = true),
            mockk(relaxed = true), mockk(relaxed = true), mockk(relaxed = true),
        )
        val resolver = mockk<ContentResolver>(relaxed = true) {
            every { getType(any()) } returns "application/octet-stream"
            every { openInputStream(any()) } answers { ByteArrayInputStream(ByteArray(8)) }
        }
        vm.uploadMedia(listOf(mockk<Uri>(relaxed = true)), resolver)
        until("still uploading") { !vm.isUploading.value }
        verify { lane.markUploadFailed("u", any()) }
        verify(exactly = 0) { lane.markUploadSuccess(any()) }
    }

    private fun bitmap(w: Int, h: Int, alpha: Boolean) = mockk<Bitmap>(relaxed = true) {
        every { width } returns w; every { height } returns h; every { hasAlpha() } returns alpha
    }

    @Test fun `a cover taken upright is turned, and a see-through one goes on white`() {
        mockkStatic(Bitmap::class)
        val turned = bitmap(3000, 4000, alpha = false)
        val solid = bitmap(100, 100, alpha = false)
        every { Bitmap.createBitmap(any<Bitmap>(), any(), any(), any(), any(), any(), any()) } returns turned
        every { Bitmap.createBitmap(any<Int>(), any<Int>(), any<Bitmap.Config>()) } returns solid
        mockkConstructor(android.graphics.Matrix::class)
        every { anyConstructed<android.graphics.Matrix>().postRotate(any()) } returns true
        assertSame(turned, uprightForJpeg(bitmap(2000, 1500, alpha = false), 90, 3000))
        verify { anyConstructed<android.graphics.Matrix>().postRotate(90f) }

        val plain = bitmap(100, 100, alpha = false)
        assertSame("nothing to do", plain, uprightForJpeg(plain, 0, 3000))
        assertSame(solid, uprightForJpeg(bitmap(100, 100, alpha = true), 0, 3000))
        verify { solid.eraseColor(android.graphics.Color.WHITE) }
    }

    /** The form can't run here; an edit built on the details of the tap is what put old values back. */
    @Test fun `a group's edits are made on the details as they are`() {
        val form = File("src/main/java/com/nostrvault/ui/screens/groups/GroupDetailsForm.kt").readText()
        assertFalse(form.contains("details.copy("))
        for (screen in listOf("GroupEditScreen", "GroupCreateScreen")) {
            assertTrue(screen, File("src/main/java/com/nostrvault/ui/screens/groups/$screen.kt").readText().contains("details = edit(details)"))
        }
        val covers = File("src/main/java/com/nostrvault/ui/screens/podcasts/publish/PodcastPublishViewModel.kt").readText()
        assertTrue("the cover's own turn is read", covers.contains("uprightForJpeg(bitmap, rotation, 3000)"))
    }
}
