package com.nostrvault.service

import android.content.Context
import android.util.Log
import com.nostrvault.data.model.FollowingSnapshot
import com.nostrvault.data.model.FollowingSnapshotStore
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.json.Json
import java.io.File
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.util.UUID
import javax.inject.Inject
import javax.inject.Singleton

/**
 * The copies of each account's follow list (kind 3) saved on this phone, one each time it changes. Shown and
 * restored on the follows page of List backups (FollowCopiesSections).
 * Auto-snapshots on contact list load, deduplicates against the most
 * recent snapshot, and auto-prunes to MAX_SNAPSHOTS.
 *
 * Port of FollowingBackupService.swift.
 */
@Singleton
class FollowingBackupService @Inject constructor(
    @ApplicationContext private val context: Context,
) {
    companion object {
        private const val TAG = "FollowingBackup"
    }

    private val json = Json { ignoreUnknownKeys = true; prettyPrint = true }

    private val _snapshots = MutableStateFlow<List<FollowingSnapshot>>(emptyList())
    val snapshots: StateFlow<List<FollowingSnapshot>> = _snapshots.asStateFlow()

    /** Whose file [snapshots] holds. Writes for another account reload first,
     *  so one account's list is never saved into another's file (iOS:
     *  loadedAccountKey). */
    private var loadedAccountKey: String? = null

    @Synchronized
    fun loadSnapshots(forAccountKey: String) {
        loadedAccountKey = forAccountKey
        _snapshots.value = snapshotsFor(forAccountKey)
    }

    /** [forAccountKey]'s saved snapshots, read from its file without touching [snapshots]. */
    @Synchronized
    fun snapshotsFor(forAccountKey: String): List<FollowingSnapshot> {
        val file = snapshotFile(forAccountKey)
        if (!file.exists()) return emptyList()
        return try {
            json.decodeFromString<FollowingSnapshotStore>(file.readText()).snapshots
        } catch (e: Exception) {
            Log.w(TAG, "Failed to load snapshots: ${e.message}")
            emptyList()
        }
    }

    /**
     * Create a snapshot if the current contact list differs from the most recent snapshot.
     * Call this after the contact list (kind 3) loads from the relay.
     */
    @Synchronized
    fun maybeCreateSnapshot(
        pubkeys: List<String>,
        pTags: List<List<String>>,
        contactListContent: String,
        contactListCreatedAt: Long? = null,
        forAccountKey: String,
    ) {
        if (pubkeys.isEmpty()) return
        if (loadedAccountKey != forAccountKey) loadSnapshots(forAccountKey)

        val currentSet = pubkeys.toSet()
        val latest = _snapshots.value.firstOrNull()

        // Skip if identical to most recent snapshot — but adopt a newer created_at
        // so the local-edit guard reflects the latest publish.
        if (latest != null && latest.pubkeys.toSet() == currentSet) {
            if (contactListCreatedAt != null && contactListCreatedAt > (latest.contactListCreatedAt ?: 0L)) {
                val updated = _snapshots.value.toMutableList()
                updated[0] = latest.copy(contactListCreatedAt = contactListCreatedAt)
                _snapshots.value = updated
                saveSnapshots(forAccountKey, updated)
            }
            return
        }

        val snapshot = FollowingSnapshot(
            id = UUID.randomUUID().toString(),
            capturedAt = System.currentTimeMillis(),
            pubkeys = pubkeys,
            pTags = pTags,
            contactListContent = contactListContent,
            contactListCreatedAt = contactListCreatedAt,
        )

        val updated = (listOf(snapshot) + _snapshots.value)
            .take(FollowingSnapshotStore.MAX_SNAPSHOTS)
        _snapshots.value = updated
        saveSnapshots(forAccountKey, updated)
    }

    /**
     * The created_at of the most recent durable snapshot for an account, or 0 if
     * none. Primes the contact-list overwrite guard so an older relay copy can't
     * clobber a newer local edit — even after the feed snapshot TTL.
     */
    @Synchronized
    fun latestContactListCreatedAt(forAccountKey: String): Long {
        loadSnapshots(forAccountKey)
        return _snapshots.value.firstOrNull()?.contactListCreatedAt ?: 0L
    }

    @Synchronized
    fun deleteSnapshot(id: String, forAccountKey: String) {
        if (loadedAccountKey != forAccountKey) loadSnapshots(forAccountKey)
        val updated = _snapshots.value.filter { it.id != id }
        _snapshots.value = updated
        saveSnapshots(forAccountKey, updated)
    }

    private fun saveSnapshots(forAccountKey: String, snapshots: List<FollowingSnapshot>) {
        try {
            val store = FollowingSnapshotStore(snapshots = snapshots)
            // Written next to it, then swapped in: a write cut off half way must not cost the copies already saved.
            val file = snapshotFile(forAccountKey)
            val next = File(file.parentFile, "${file.name}.new")
            next.writeText(json.encodeToString(FollowingSnapshotStore.serializer(), store))
            Files.move(next.toPath(), file.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE)
        } catch (e: Exception) {
            Log.e(TAG, "Failed to save snapshots: ${e.message}")
        }
    }

    private fun snapshotFile(accountKey: String): File {
        return File(context.filesDir, "following_snapshots_${accountKey}.json")
    }
}
