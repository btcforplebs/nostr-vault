package com.nostrvault.ui.components

import android.content.Context
import android.net.Uri
import android.provider.DocumentsContract
import androidx.activity.compose.LocalActivityResultRegistryOwner
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Row
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.SaveAlt
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.TrustRankCopy
import com.nostrvault.di.ApplicationScope
import com.nostrvault.service.DiscoveryReachStore
import com.nostrvault.service.TrustRankCopyStore
import com.nostrvault.ui.screens.dashboard.DashDivider
import com.nostrvault.ui.screens.dashboard.DashRow
import com.nostrvault.ui.screens.dashboard.RowButton
import com.nostrvault.ui.screens.dashboard.RowState
import com.nostrvault.ui.screens.settings.ExportFile
import dagger.hilt.android.lifecycle.HiltViewModel
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.io.InputStream
import java.io.OutputStream
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import javax.inject.Inject

/**
 * The ranking saved as a file for the web app, which has no other way to get it. It is the engine's own
 * `wot_rank_<account>.json`, byte for byte. iOS `RankFile.swift` and `SaveRankingRow.swift`.
 */
internal object RankFile {
    const val TITLE = "Save ranking for the web"
    const val NOTE = "Add the file in the web app to open Hops 3 to 5 there. Keep it private: it shows how people in your network score."
    const val SAVED = "Saved. Keep the file private."
    const val UNREADABLE = "Couldn't read your ranking, so nothing was saved. Try again."
    const val SWITCHED = "The account changed, so nothing was saved."
    const val INTERRUPTED = "The save was interrupted, so nothing was saved. Try again."
    const val NO_PICKER = "This device has no app to pick a place for the file."
    const val FAILED = "Couldn't save the file. Check the free space there, then try again."
    const val LEFT_HALF = "Couldn't save the whole file, and the part that was written couldn't be removed. Delete it, then try again."
    const val DAMAGED = "The save failed partway, and the file you replaced may be damaged. Save again."

    /** Dated by when it was ranked, and without the account's key. */
    fun name(builtAt: Long, zone: TimeZone = TimeZone.getDefault()): String {
        val day = SimpleDateFormat("yyyy-MM-dd", Locale.US).apply { timeZone = zone }
        return "Nostr Vault ranking ${day.format(Date(builtAt * 1000))}.json"
    }

    /** [file] as it is, when it is [account]'s and checks out ([TrustRankCopy.parse]). */
    fun read(file: File, account: String): ByteArray? = runCatching {
        file.readBytes().takeIf { TrustRankCopy.parse(it.decodeToString(throwOnInvalidSequence = true), account) != null }
    }.getOrNull()

    /** The file the save picker gave back. */
    class Dest(
        val read: () -> InputStream?,
        val write: (mode: String) -> OutputStream?,
        /** Best effort: not every place lets a file be deleted. */
        private val delete: () -> Unit,
    ) {
/** Null when it can't be read, so nobody knows what it holds. */
        fun isEmpty(): Boolean? = runCatching { read()?.use { it.read() == -1 } }.getOrNull()

        /** Deletes a file this save made, or at least empties it. */
        fun remove() {
            runCatching { delete() }
            if (isEmpty() == false) runCatching { write("wt")?.close() }
        }
    }

    /**
     * Saves [account]'s ranking (null: nobody knows whose the picker was opened for) to [dest], and says how it went.
     * [source] is read only now, while [active] is still [account].
     */
    fun save(account: String?, active: () -> String, source: (account: String) -> File?, dest: Dest, newTemp: () -> File): String {
        fun nothing(why: String) = why.also { if (dest.isEmpty() == true) dest.remove() }
        if (account.isNullOrEmpty()) return nothing(INTERRUPTED)
        if (account != active()) return nothing(SWITCHED)
        val bytes = source(account)?.let { read(it, account) } ?: return nothing(UNREADABLE)
        if (account != active()) return nothing(SWITCHED)
        val wasNew = dest.isEmpty() == true
        val temps = mutableListOf<File>()
        fun temp() = newTemp().also { temps += it }
        return try {
            val out = ExportFile(dest.read, dest.write, dest::remove, ::temp)
            out.save(temp().apply { writeBytes(bytes) })
            SAVED
        } catch (e: Exception) {
            if (wasNew) dest.remove()
            when {
                wasNew && dest.isEmpty() == false -> LEFT_HALF
                e.message == ExportFile.NOT_PUT_BACK -> DAMAGED
                e.message == ExportFile.UNREADABLE -> ExportFile.UNREADABLE
                else -> FAILED
            }
        } finally {
            temps.forEach { it.delete() }
        }
    }
}

@HiltViewModel
class SaveRankingViewModel @Inject constructor(
    @ApplicationContext private val context: Context,
    private val configStore: ConfigStore,
    private val copies: TrustRankCopyStore,
    reach: DiscoveryReachStore,
    /** Runs the save, so closing My Web doesn't cut it short. */
    @ApplicationScope private val appScope: CoroutineScope,
) : ViewModel() {
    /** Only while the active account has a ranking here that checks out. */
    val canSave: StateFlow<Boolean> = combine(reach.copy, configStore.activeAccountHexPubkey) { copy, me -> copy != null && copy.account == me }
        .stateIn(viewModelScope, SharingStarted.Eagerly, false)

    private val _busy = MutableStateFlow(false)
    val busy: StateFlow<Boolean> = _busy.asStateFlow()

    /** How the last save went, and the account that was active then: nobody else is shown it. */
    private val said = MutableStateFlow<Pair<String, String>?>(null)
    val status: StateFlow<String?> = combine(said, configStore.activeAccountHexPubkey) { s, me -> s?.takeIf { it.first == me }?.second }
        .stateIn(viewModelScope, SharingStarted.Eagerly, null)

    private fun say(text: String) { said.value = configStore.activeAccountHexPubkey.value to text }

    /** My Web closed: how the last save went was there to read. */
    fun closed() { if (!_busy.value) said.value = null }

    /** Reads the ranking again, as it may have changed since the row was drawn, then has [pick] open the save picker. */
    fun ask(pick: (account: String, name: String) -> Unit) {
        if (_busy.value) return
        _busy.value = true
        said.value = null
        val me = configStore.activeAccountHexPubkey.value
        viewModelScope.launch {
            try {
                val copy = copies.copyFor(me)
                when {
                    me != configStore.activeAccountHexPubkey.value -> Unit
                    copy == null -> say(RankFile.UNREADABLE)
                    else -> try {
                        pick(me, RankFile.name(copy.builtAt))
                    } catch (_: android.content.ActivityNotFoundException) {
                        say(RankFile.NO_PICKER)
                    }
                }
            } finally {
                _busy.value = false
            }
        }
    }

    /** [account]: the one the picker was opened for. */
    fun save(account: String?, to: Uri) {
        _busy.value = true
        appScope.launch(Dispatchers.Main.immediate) {
            try {
                say(withContext(Dispatchers.IO) {
                    RankFile.save(
                        account, active = { configStore.activeAccountHexPubkey.value },
                        source = { who -> configStore.config.value.relayDataDir?.let { File(it, TrustRankCopyStore.fileName(who)) } },
                        dest = dest(to), newTemp = { File.createTempFile("ranking", null, context.cacheDir) },
                    )
                })
            } finally {
                _busy.value = false
            }
        }
    }

    private fun dest(uri: Uri): RankFile.Dest {
        val files = context.contentResolver
        return RankFile.Dest(
            read = { files.openInputStream(uri) },
            write = { files.openOutputStream(uri, it) },
            delete = {
                if (!runCatching { DocumentsContract.deleteDocument(files, uri) }.getOrDefault(false)) files.delete(uri, null, null)
            },
        )
    }
}

/** The save button's model, with its picker's answer always listened for: the row itself goes when the account changes. */
internal class SaveRanking(val model: SaveRankingViewModel, val press: () -> Unit)

@Composable
internal fun rememberSaveRanking(model: SaveRankingViewModel = hiltViewModel()): SaveRanking {
    var account by rememberSaveable { mutableStateOf<String?>(null) }
    val registry = LocalActivityResultRegistryOwner.current?.activityResultRegistry
    var picker by remember { mutableStateOf<ActivityResultLauncher<String>?>(null) }
    // Its own fixed key, not rememberLauncherForActivityResult's: when My Web or the app was closed behind the
    // picker, the answer waits for the next open, and the empty file it made is cleaned up then.
    DisposableEffect(registry, model) {
        val launcher = registry?.register("save-ranking", ActivityResultContracts.CreateDocument("application/json")) { uri ->
            val picked = account
            account = null
            if (uri != null) model.save(picked, uri)
        }
        picker = launcher
        onDispose { launcher?.unregister(); model.closed() }
    }
    return remember(model) {
        SaveRanking(model) {
            model.ask { me, name ->
                account = me
                picker?.launch(name)
            }
        }
    }
}

/** "Save ranking for the web" with its note, or how the last save went. Nothing without a ranking. */
@Composable
internal fun SaveRankingRow(save: SaveRanking) {
    val canSave by save.model.canSave.collectAsState()
    val busy by save.model.busy.collectAsState()
    val status by save.model.status.collectAsState()
    if (!canSave) return
    DashDivider()
    DashRow(Icons.Filled.SaveAlt, RankFile.TITLE, status ?: RankFile.NOTE, RowState.INFO) {
        Row(Modifier.semantics { contentDescription = RankFile.TITLE }) {
            RowButton("Save", isLoading = busy, onClick = save.press)
        }
    }
}
