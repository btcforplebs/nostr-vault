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
 *
 * Kept per viewing account (a folder each, named by its hex key), so one
 * account never sees which profiles another opened, and removing an account
 * deletes its folder ([forget]).
 */
class ProfilePageCache(
    private val dir: () -> File?,
    private val maxProfiles: Int = MAX_PROFILES,
    private val notesEach: Int = NOTES_EACH,
    /** The folder of builds up to 3.5.3 (167): a page kept there can have years missing in its middle. Never read, deleted once. */
    private val before: () -> File? = { null },
) {
    private val json = Json { ignoreUnknownKeys = true }
    private val serializer = ListSerializer(FeedNote.serializer())

    /** [pubkey]'s kept notes as [account] last saw them, newest first; empty when none or unreadable. */
    fun load(account: String, pubkey: String): List<FeedNote> {
        val file = fileFor(account, pubkey) ?: return emptyList()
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
    fun save(account: String, pubkey: String, notes: List<FeedNote>) {
        val file = fileFor(account, pubkey) ?: return
        val page = notes.filter { it.pubkey == pubkey || it.repostedBy == pubkey }
            .sortedByDescending { it.createdAt }
            .take(notesEach)
        if (page.isEmpty()) return
        dropBefore()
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
    fun saveLater(account: String, pubkey: String, notes: List<FeedNote>) {
        if (notes.isEmpty()) return
        io.launch { save(account, pubkey, notes) }
    }

    /** Deletes everything [account] kept (the account was removed), and the shared files from before accounts had their own. */
    @Synchronized
    fun forget(account: String) {
        dropBefore()
        val root = dir() ?: return
        if (HEX64.matches(account)) File(root, account).deleteRecursively()
        root.listFiles { f -> f.isFile && f.name.endsWith(".json") }?.forEach { it.delete() }
    }

    private var beforeDropped = false

    /** Only that one folder, and only while it isn't the one in use. */
    private fun dropBefore() {
        if (beforeDropped) return
        val old = before() ?: return
        if (old == dir()) return
        beforeDropped = true
        try { old.deleteRecursively() } catch (_: Exception) { }
    }

    private val io = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    private fun trim(folder: File) {
        val files = folder.listFiles { f -> f.name.endsWith(".json") } ?: return
        if (files.size <= maxProfiles) return
        files.sortedByDescending { it.lastModified() }.drop(maxProfiles).forEach { it.delete() }
    }

    private fun fileFor(account: String, pubkey: String): File? {
        if (!HEX64.matches(pubkey) || !HEX64.matches(account)) return null
        return dir()?.let { File(File(it, account), "$pubkey.json") }
    }

    companion object {
        const val MAX_PROFILES = 100
        const val NOTES_EACH = 20
        private val HEX64 = Regex("^[0-9a-f]{64}$")

        /** Beside the old folder; its pages have no gap in them (ProfileTimeline.wholeNotes). */
        const val FOLDER = "profile_pages_in_order"

        /** The app's copy, next to the profile cache (see [ProfileRepository.init]). */
        val shared = ProfilePageCache(
            { ProfileRepository.profilePagesDir?.resolveSibling(FOLDER) }, before = { ProfileRepository.profilePagesDir },
        )
    }
}
