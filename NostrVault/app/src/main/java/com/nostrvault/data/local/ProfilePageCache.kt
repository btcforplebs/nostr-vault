package com.nostrvault.data.local

import com.nostrvault.data.model.FeedNote
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.Json
import java.io.File

/**
 * The first page of notes of the last [maxProfiles] profiles opened, one
 * small file each, so reopening someone after an app restart shows their
 * notes from disk at once while the relays catch up. Before, even a
 * most-visited profile started from an empty list after every restart
 * (NV_PROFILE_LOAD_ANDROID 2026-12-07, fix 2). Oldest-touched files go
 * first. Call off the main thread.
 */
class ProfilePageCache(
    private val dir: () -> File?,
    private val maxProfiles: Int = MAX_PROFILES,
    private val notesEach: Int = NOTES_EACH,
) {
    private val json = Json { ignoreUnknownKeys = true }
    private val serializer = ListSerializer(FeedNote.serializer())

    /** [pubkey]'s kept notes, newest first; empty when none or unreadable. */
    fun load(pubkey: String): List<FeedNote> {
        val file = fileFor(pubkey) ?: return emptyList()
        if (!file.exists()) return emptyList()
        return try {
            json.decodeFromString(serializer, file.readText()).also { file.setLastModified(System.currentTimeMillis()) }
        } catch (_: Exception) {
            file.delete()
            emptyList()
        }
    }

    /** Keeps [pubkey]'s newest [notesEach] own notes, then drops the oldest-touched profiles past [maxProfiles]. */
    @Synchronized
    fun save(pubkey: String, notes: List<FeedNote>) {
        val file = fileFor(pubkey) ?: return
        val page = notes.filter { it.pubkey == pubkey || it.repostedBy == pubkey }
            .sortedByDescending { it.createdAt }
            .take(notesEach)
        if (page.isEmpty()) return
        try {
            file.parentFile?.mkdirs()
            val tmp = File(file.parentFile, file.name + ".tmp")
            tmp.writeText(json.encodeToString(serializer, page))
            if (!tmp.renameTo(file)) { file.delete(); tmp.renameTo(file) }
            file.setLastModified(System.currentTimeMillis())
            trim(file.parentFile ?: return)
        } catch (_: Exception) { }
    }

    /** [save] on a background thread; safe to call as a screen closes. */
    fun saveLater(pubkey: String, notes: List<FeedNote>) {
        if (notes.isEmpty()) return
        io.launch { save(pubkey, notes) }
    }

    private val io = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    private fun trim(folder: File) {
        val files = folder.listFiles { f -> f.name.endsWith(".json") } ?: return
        if (files.size <= maxProfiles) return
        files.sortedByDescending { it.lastModified() }.drop(maxProfiles).forEach { it.delete() }
    }

    private fun fileFor(pubkey: String): File? {
        if (!HEX64.matches(pubkey)) return null
        return dir()?.let { File(it, "$pubkey.json") }
    }

    companion object {
        const val MAX_PROFILES = 100
        const val NOTES_EACH = 20
        private val HEX64 = Regex("^[0-9a-f]{64}$")

        /** The app's copy, in the profile cache folder (see [ProfileRepository.init]). */
        val shared = ProfilePageCache({ ProfileRepository.profilePagesDir })
    }
}
