package com.nostrvault.ui.screens.settings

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

    @Before fun setUp() {
        Dispatchers.setMain(UnconfinedTestDispatcher())
        every { resolver.delete(any(), any(), any()) } answers { deletes.incrementAndGet() }
        every { resolver.openOutputStream(any()) } answers { ByteArrayOutputStream() }
        every { resolver.openOutputStream(any(), any()) } answers { ByteArrayOutputStream() }
    }

    @After fun tearDown() = Dispatchers.resetMain()

    private fun viewModel(): BackupSettingsViewModel {
        val context = mockk<Context>(relaxed = true) {
            every { cacheDir } returns tmp.root
            every { filesDir } returns tmp.root
            every { contentResolver } returns resolver
        }
        return BackupSettingsViewModel(context, mockk(relaxed = true), relay, history, mockk(relaxed = true), CoroutineScope(SupervisorJob()))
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
}
