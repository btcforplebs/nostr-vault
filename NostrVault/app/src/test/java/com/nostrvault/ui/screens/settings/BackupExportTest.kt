package com.nostrvault.ui.screens.settings

import java.util.concurrent.TimeUnit
import java.util.concurrent.CountDownLatch
import android.content.ContentResolver
import android.content.Context
import android.net.Uri
import androidx.lifecycle.ViewModelStore
import com.nostrvault.data.local.VaultHistory
import com.nostrvault.data.local.VaultHistoryStore
import com.nostrvault.service.RelayImportService
import io.mockk.coEvery
import io.mockk.coVerify
import io.mockk.every
import io.mockk.mockk
import io.mockk.verify
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** Settings > Backup & Restore: an export finishes when you leave, and a failed one spares the file already there. */
@OptIn(ExperimentalCoroutinesApi::class)
class BackupExportTest {
    @get:Rule val tmp = TemporaryFolder()

    private val dest = mockk<Uri>()
    private val resolver = mockk<ContentResolver>(relaxed = true)
    private val relay = mockk<RelayImportService>()
    private val history = mockk<VaultHistoryStore>(relaxed = true)
    private val deletes = AtomicInteger()
    private val mirroredHere = com.nostrvault.service.AutoMirrorSaved(dir = null)

    @Before fun setUp() {
        Dispatchers.setMain(UnconfinedTestDispatcher())
        every { resolver.delete(any(), any(), any()) } answers { deletes.incrementAndGet() }
        every { resolver.openOutputStream(any()) } answers { ByteArrayOutputStream() }
        every { resolver.openOutputStream(any(), any()) } answers { ByteArrayOutputStream() }
    }

    @After fun tearDown() = Dispatchers.resetMain()

    private val job by lazy { BackupJob(HeldBackups(tmp.root.resolve("export-old"))) }

    private fun viewModel(): BackupSettingsViewModel {
        val context = mockk<Context>(relaxed = true) {
            every { cacheDir } returns tmp.root
            every { filesDir } returns tmp.root
            every { contentResolver } returns resolver
        }
        return BackupSettingsViewModel(context, mockk(relaxed = true), relay, history, mockk(relaxed = true), mirroredHere, CoroutineScope(SupervisorJob()), job)
    }

    private fun holds(bytes: ByteArray) = every { resolver.openInputStream(any()) } answers { ByteArrayInputStream(bytes) }

    @Test fun `leaving the page mid-export still finishes it`() {
        holds(ByteArray(0))
        val export = CompletableDeferred<Int>()
        coEvery { relay.withRelayStopped(any(), any()) } coAnswers { export.await() }
        val vm = viewModel()
        val page = ViewModelStore().apply { put("backup", vm) }
        vm.exportNotes(dest)
        coVerify(timeout = 5_000) { relay.withRelayStopped(any(), any()) }
        page.clear()
        export.complete(0)
        verify(timeout = 5_000, exactly = 1) { history.record(VaultHistory.Entry.NOTES_BACKUP) }
        waitFor { !vm.busy.value }
    }

    @Test fun `a refused export never deletes the backup that was there`() {
        holds("the good backup".toByteArray())
        coEvery { relay.withRelayStopped(any(), any()) } returns RelayImportService.BUSY_CODE
        val vm = viewModel()
        vm.exportNotes(dest)
        waitFor { !vm.busy.value }
        assertEquals("Error: ${RelayImportService.BUSY_LINE}", vm.status.value)
        assertEquals(0, deletes.get())
    }

    @Test fun `a refused export still removes the empty file the picker made`() {
        holds(ByteArray(0))
        coEvery { relay.withRelayStopped(any(), any()) } returns 1
        val vm = viewModel()
        vm.exportNotes(dest)
        waitFor { !vm.busy.value }
        assertEquals(1, deletes.get())
    }

    private fun waitFor(done: () -> Boolean) {
        val until = System.currentTimeMillis() + 5_000
        while (!done()) { check(System.currentTimeMillis() < until) { "timed out" }; Thread.sleep(10) }
    }

    @Test fun `a reopened page sees the running export until its last byte, and can't start another`() {
        holds("the good backup".toByteArray())
        coEvery { relay.withRelayStopped(any(), any()) } returns 0
        val writing = CountDownLatch(1)
        val go = CountDownLatch(1)
        every { resolver.openOutputStream(any(), any()) } answers {
            writing.countDown()
            go.await(5, TimeUnit.SECONDS)
            ByteArrayOutputStream()
        }
        val first = viewModel()
        val page = ViewModelStore().apply { put("backup", first) }
        first.exportNotes(dest)
        assertEquals(true, writing.await(5, TimeUnit.SECONDS))
        page.clear()
        val reopened = viewModel()
        assertEquals(true, reopened.busy.value)
        assertEquals("Exporting notes…", reopened.status.value)
        reopened.exportNotes(dest)
        go.countDown()
        waitFor { !reopened.busy.value }
        assertEquals("Notes exported", reopened.status.value)
        verify(exactly = 1) { resolver.openOutputStream(any(), any()) }
        assertEquals(null, reopened.held.value)
    }

    /** As the last run of the app left it. */
    private fun keepOldBackup() = job.held.start().apply {
        writeText("the good backup")
        job.held.complete(this, "mine.zip")
        job.held.keep(this)
        holds(ByteArray(0))
    }

    @Test fun `a kept old backup is offered on the next open, saved, then gone`() {
        val zip = keepOldBackup()
        val out = ByteArrayOutputStream()
        every { resolver.openOutputStream(any(), any()) } returns out
        val vm = viewModel()
        waitFor { vm.held.value != null }
        assertEquals("mine.zip", vm.held.value?.name)
        vm.saveHeld(dest)
        waitFor { vm.held.value == null && !vm.busy.value }
        assertEquals("the good backup", out.toString())
        assertEquals("Old backup saved", vm.status.value)
        assertEquals(false, zip.exists())
    }

    @Test fun `a kept old backup stays when saving it fails`() {
        val zip = keepOldBackup()
        every { resolver.openOutputStream(any(), any()) } returns null
        val vm = viewModel()
        waitFor { vm.held.value != null }
        vm.saveHeld(dest)
        waitFor { vm.status.value.startsWith("Error") && !vm.busy.value }
        assertEquals(zip, vm.held.value?.zip)
    }

    @Test fun `restoring a media backup takes its files off Auto-Mirror's list`() {
        val bytes = "restored photo".toByteArray()
        val sha = java.security.MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
        val zip = ByteArrayOutputStream().also { out ->
            java.util.zip.ZipOutputStream(out).use { z -> z.putNextEntry(java.util.zip.ZipEntry("$sha.jpg")); z.write(bytes); z.closeEntry() }
        }.toByteArray()
        holds(zip)
        mirroredHere.record(sha)
        val vm = viewModel()
        vm.importMedia(dest)
        waitFor { !vm.busy.value }
        assertEquals("Media restored", vm.status.value)
        assertEquals(false, mirroredHere.contains(sha))
        // And a run still storing it can't list it again.
        mirroredHere.record(sha)
        assertEquals(false, mirroredHere.contains(sha))
    }
}
