package com.nostrvault.ui.screens.settings

import android.content.Context
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.withContext
import java.io.File
import javax.inject.Inject
import javax.inject.Singleton

/**
 * The one Backup & Restore job, app-wide: it carries on after the page is left, so a reopened page must see it. Two
 * exports into one file left a mix of both. Busy until the last byte is in the person's file.
 */
@Singleton
class BackupJob(val held: HeldBackups) {
    @Inject constructor(@ApplicationContext context: Context) : this(HeldBackups(File(context.filesDir, "export-old")))

    val busy = MutableStateFlow(false)
    val status = MutableStateFlow("")
    /** An old backup kept from an export that broke off, to save or delete. */
    val kept = MutableStateFlow<HeldBackup?>(null)

    suspend fun lookForKept() { kept.value = withContext(Dispatchers.IO) { held.oldest() } }

    /** False when one is running already. */
    fun begin(): Boolean = busy.compareAndSet(expect = false, update = true)
}
