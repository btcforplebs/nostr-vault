package com.nostrvault.ui.screens.settings

import android.content.Context
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.di.ApplicationScope
import com.nostrvault.relay.BlossomArchive
import com.nostrvault.relay.HavenBridge
import com.nostrvault.service.RelayImportService
import com.nostrvault.ui.theme.*
import dagger.hilt.android.lifecycle.HiltViewModel
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import javax.inject.Inject

@HiltViewModel
class BackupSettingsViewModel @Inject constructor(
    @ApplicationContext private val context: Context,
    private val configStore: ConfigStore,
    private val relayImportService: RelayImportService,
    /** Exports here count as the Vault Dashboard's backups too (iOS VaultHistory). */
    private val vaultHistory: com.nostrvault.data.local.VaultHistoryStore,
    /** A restored file is wanted here again: it comes off "Delete from this device"'s list. */
    private val removedHere: com.nostrvault.service.DeviceRemovedHashes,
    /** And a restore is a hand save: off Auto-Mirror's list, so turning it off never offers it (Tron, #4553). */
    private val mirroredHere: com.nostrvault.service.AutoMirrorSaved,
    /** Runs the export or import, so leaving the page doesn't cut it short (a half-made export, a stopped vault). */
    @ApplicationScope private val appScope: CoroutineScope,
    private val job: BackupJob,
) : ViewModel() {
    val busy = job.busy.asStateFlow()

    private val _status = job.status
    val status = _status.asStateFlow()

    val held = job.kept.asStateFlow()

    init {
        viewModelScope.launch { job.lookForKept() }
    }

    /** The result was there to read; the next visit starts clean. */
    override fun onCleared() {
        if (!job.busy.value) _status.value = ""
    }

    fun saveHeld(dest: Uri) {
        viewModelScope.launch {
            // The app can have been closed behind the save picker.
            if (held.value == null) job.lookForKept()
            val zip = held.value?.zip ?: return@launch
            run("Saving the old backup…", "Old backup saved", dest = dest, ready = zip, onSuccess = { job.held.discard(zip) }) { 0 }
        }
    }

    fun deleteHeld() {
        val zip = held.value?.zip ?: return
        viewModelScope.launch {
            withContext(Dispatchers.IO) { job.held.discard(zip) }
            job.lookForKept()
        }
    }

    private val blossomDir: String
        get() = File(File(context.filesDir, "relay_data"), "blossom").absolutePath

    // Notes export/import touch the databases, which the running relay holds open
    // in-process. They must run with the relay stopped (withRelayStopped), then it
    // restarts. Media export/import only read and write the blossom
    // directory (BlossomArchive, the iOS file naming) — no relay stop.

    fun exportNotes(dest: Uri) = run(
        "Exporting notes…", "Notes exported", dest = dest, stopRelay = true,
        onSuccess = { vaultHistory.record(com.nostrvault.data.local.VaultHistory.Entry.NOTES_BACKUP) },
    ) { tmp ->
        HavenBridge.backupDatabase(tmp.absolutePath)
    }

    /**
     * Only a backup of this account's own notes is restored, as in setup: the owner-checked restore refuses one
     * that holds no notes signed by the owner (Tron's import risks, 2026-11-05).
     */
    fun importNotes(src: Uri) = run(
        "Restoring notes…", "Notes restored", src = src, stopRelay = true, failMessage = ::restoreFailText,
    ) { tmp ->
        HavenBridge.restoreOwnBackup(tmp.absolutePath)
    }

    fun exportMedia(
        dest: Uri,
    ) = run("Exporting media…", "Media exported", dest = dest, onSuccess = { vaultHistory.record(com.nostrvault.data.local.VaultHistory.Entry.MEDIA_BACKUP) }) { tmp ->
        BlossomArchive.export(File(blossomDir), tmp)
        0
    }

    fun importMedia(src: Uri) = run("Restoring media…", "Media restored", src = src) { tmp ->
        val result = BlossomArchive.import(tmp, File(blossomDir), onImported = { removedHere.allow(it); mirroredHere.savedByHand(it) })
        result.failure()?.let { error(it) }
        0
    }

    /**
     * Bridges SAF (content Uris) to the Go bridge (filesystem paths) via a temp file.
     * For export: [op] writes the temp file, then it's copied to [dest].
     * For import: [src] is copied to the temp file, then [op] consumes it.
     * When [stopRelay] is true, [op] runs with the relay stopped (DB exclusivity).
     */
    private fun run(
        working: String,
        done: String,
        dest: Uri? = null,
        src: Uri? = null,
        stopRelay: Boolean = false,
        onSuccess: () -> Unit = {},
        failMessage: (Int) -> String = ::exportFailText,
        /** Already made: copied to [dest] as it is. */
        ready: File? = null,
        op: (File) -> Int,
    ) {
        if (!job.begin()) return
        appScope.launch(Dispatchers.Main.immediate) {
            _status.value = working
            try {
                val tmp = withContext(Dispatchers.IO) {
                    File.createTempFile("backup", ".zip", context.cacheDir)
                }
                try {
                    if (src != null) {
                        withContext(Dispatchers.IO) {
                            context.contentResolver.openInputStream(src)?.use { input ->
                                tmp.outputStream().use { input.copyTo(it) }
                            } ?: error("Could not open backup file")
                        }
                    }
                    // DB ops need the relay stopped for exclusive access; media ops don't.
                    val code = if (stopRelay) {
                        relayImportService.withRelayStopped(onStatus = { _status.value = it }) { op(tmp) }
                    } else {
                        withContext(Dispatchers.IO) { op(tmp) }
                    }
                    if (code != 0) error(failMessage(code))
                    if (dest != null) {
                        withContext(Dispatchers.IO) {
                            ExportFile.of(context, dest, job.held).save(ready ?: tmp)
                        }
                    }
                } finally {
                    withContext(Dispatchers.IO) { tmp.delete() }
                }
                onSuccess()
                _status.value = done
            } catch (e: Exception) {
                // The picker made a new file before anything was written: a failed export must not leave it empty.
                // One that was there before the export stays.
                if (dest != null) withContext(Dispatchers.IO) { ExportFile.of(context, dest, job.held).discardIfEmpty() }
                _status.value = "Error: ${e.message}"
            } finally {
                job.lookForKept()
                job.busy.value = false
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun BackupSettingsScreen(
    onBack: () -> Unit,
    viewModel: BackupSettingsViewModel = hiltViewModel(),
) {
    val busy by viewModel.busy.collectAsState()
    val status by viewModel.status.collectAsState()
    val held by viewModel.held.collectAsState()

    val createNotes = rememberLauncherForActivityResult(
        ActivityResultContracts.CreateDocument("application/zip"),
    ) { uri -> uri?.let(viewModel::exportNotes) }
    val openNotes = rememberLauncherForActivityResult(
        ActivityResultContracts.OpenDocument(),
    ) { uri -> uri?.let(viewModel::importNotes) }
    val createMedia = rememberLauncherForActivityResult(
        ActivityResultContracts.CreateDocument("application/zip"),
    ) { uri -> uri?.let(viewModel::exportMedia) }
    val openMedia = rememberLauncherForActivityResult(
        ActivityResultContracts.OpenDocument(),
    ) { uri -> uri?.let(viewModel::importMedia) }

    val saveHeld = rememberLauncherForActivityResult(
        ActivityResultContracts.CreateDocument("application/zip"),
    ) { uri -> uri?.let(viewModel::saveHeld) }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Backup & Restore") },
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(NostrVaultIcons.Back, contentDescription = "Back")
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = WindowBackground,
                    titleContentColor = PrimaryText,
                    navigationIconContentColor = PrimaryText,
                ),
            )
        },
        containerColor = WindowBackground,
    ) { padding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding)
                .verticalScroll(rememberScrollState())
                .padding(16.dp),
        ) {
            held?.takeIf { !busy }?.let {
                HeldBackupCard(onSave = { saveHeld.launch(it.name) }, onDelete = viewModel::deleteHeld)
            }
            SectionLabel("Notes (JSONL)", SettingsHelp.RELAY_BACKUP)
            BackupRow(
                title = "Export Notes",
                subtitle = "Save all notes and metadata as a JSONL backup (.zip)",
                buttonText = "Export",
                enabled = !busy,
            ) { createNotes.launch("nostrvault-notes-backup.zip") }
            BackupRow(
                title = "Import Notes",
                subtitle = "Restore notes from a Nostr Vault JSONL backup (.zip)",
                buttonText = "Import",
                enabled = !busy,
            ) { openNotes.launch(arrayOf("application/zip", "application/octet-stream")) }

            Spacer(Modifier.height(20.dp))

            SectionLabel("Media")
            BackupRow(
                title = "Export Media",
                subtitle = "Save all your vault's media as a backup (.zip)",
                buttonText = "Export",
                enabled = !busy,
            ) { createMedia.launch("nostrvault-media-backup.zip") }
            BackupRow(
                title = "Import Media",
                subtitle = "Restore media from a media backup (.zip)",
                buttonText = "Import",
                enabled = !busy,
            ) { openMedia.launch(arrayOf("application/zip", "application/octet-stream")) }

            if (busy || status.isNotEmpty()) {
                Spacer(Modifier.height(20.dp))
                if (busy) LinearProgressIndicator(
                    modifier = Modifier.fillMaxWidth(),
                    color = LocalNostrVaultColors.current.primary,
                )
                if (status.isNotEmpty()) {
                    Spacer(Modifier.height(8.dp))
                    val isError = status.startsWith("Error")
                    Text(status, color = if (isError) ErrorRed else SecondaryText, fontSize = 13.sp)
                }
            }

            Spacer(Modifier.height(32.dp))
        }
    }
}

@Composable
private fun BackupRow(
    title: String,
    subtitle: String,
    buttonText: String,
    enabled: Boolean,
    onClick: () -> Unit,
) {
    val colors = LocalNostrVaultColors.current
    Row(
        verticalAlignment = androidx.compose.ui.Alignment.CenterVertically,
        modifier = Modifier.fillMaxWidth().padding(vertical = 8.dp),
    ) {
        Column(modifier = Modifier.weight(1f)) {
            Text(title, color = PrimaryText, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
            Text(subtitle, color = SecondaryText, fontSize = 12.sp)
        }
        Spacer(Modifier.width(12.dp))
        Button(
            onClick = onClick,
            enabled = enabled,
            colors = ButtonDefaults.buttonColors(containerColor = colors.primary),
        ) { Text(buttonText) }
    }
}

/** iOS BackupSettingsView.notThisVaultsBackup (#1757), word for word. */
internal const val NOT_THIS_VAULTS_BACKUP = "This backup isn't this vault's. It holds no notes signed by the vault owner's key."

/** What a refused notes restore says (haven-go RestoreOwnBackupC: 2 = holds no notes signed by this account). */
internal fun restoreFailText(code: Int): String = when (code) {
    // Checked against this vault's owner, not the active account (haven-go's config.OwnerPubKey), so the words say
    // so: with another account active, its own backup is refused too. Same as iOS #1757.
    2 -> NOT_THIS_VAULTS_BACKUP
    com.nostrvault.service.RelayImportService.BUSY_CODE -> com.nostrvault.service.RelayImportService.BUSY_LINE
    else -> "Restore failed (code $code)."
}

/** What a failed export says. */
internal fun exportFailText(code: Int): String = when (code) {
    com.nostrvault.service.RelayImportService.BUSY_CODE -> com.nostrvault.service.RelayImportService.BUSY_LINE
    else -> "Export failed (code $code)."
}
