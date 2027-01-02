package com.nostrvault.service

import android.content.Context
import android.util.Log
import dagger.hilt.android.qualifiers.ApplicationContext
import java.io.File
import javax.inject.Inject
import javax.inject.Singleton

/**
 * The vault files Auto-Mirror saved on this device, by hash, so turning
 * Auto-Mirror off can offer to remove them (Logen 2027-01-02) and nothing else.
 *
 * Only an automatic run adds to it, and only for a file that was not in the
 * vault before the run stored it. Any other save of the same hash (an upload,
 * Save to Vault, Import media by hand, a post, a media backup restore) takes it
 * off ([savedByHand]) and keeps it off for the rest of this launch, so a run
 * that was storing the same file meanwhile can't put it back (Tron, #4553 M1).
 * A later launch sees the file already in the vault and never lists it. Files saved before this
 * list existed are not on it: nothing on disk tells them apart, so they stay.
 *
 * Adds are written at the end of a run ([saveIfChanged]); a quit before that
 * only loses adds, which keeps files. Removals are written at once: losing one
 * would keep a hand-saved file on the list.
 *
 * In filesDir, not cache: a cleared cache must not forget it. A null [dir]
 * keeps it in memory (tests).
 */
@Singleton
class AutoMirrorSaved(private val dir: File?) {
    @Inject constructor(@ApplicationContext context: Context) : this(context.filesDir)

    companion object {
        private const val FILE_NAME = "auto_mirror_saved.txt"
        private const val TAG = "AutoMirrorSaved"
    }

    private val lock = Any()
    private var hashes: LinkedHashSet<String>? = null
    private var dirty = false
    /** Saved by hand this launch: [record] skips them. */
    private val byHand = HashSet<String>()

    /** Auto-Mirror stored [sha256] in the vault, new. Kept in memory until [saveIfChanged]. */
    fun record(sha256: String) {
        val hash = sha256.lowercase()
        if (!AutoMirrorRules.isHash(hash)) return
        synchronized(lock) { if (hash !in byHand && loaded().add(hash)) dirty = true }
    }

    /** [sha256] was saved by hand: off the list, and no run puts it back this launch. */
    fun savedByHand(sha256: String) {
        val hash = sha256.lowercase()
        synchronized(lock) { byHand += hash }
        forget(hash)
    }

    /** [sha256] is gone from this device, or saved by hand ([savedByHand]): off the list, on disk now. */
    fun forget(sha256: String) {
        val hash = sha256.lowercase()
        val changed = synchronized(lock) { loaded().remove(hash) }
        if (changed) save()
    }

    fun contains(sha256: String): Boolean = synchronized(lock) { sha256.lowercase() in loaded() }

    /** Every hash on the list, oldest first. */
    fun all(): List<String> = synchronized(lock) { loaded().toList() }

    fun saveIfChanged() {
        if (synchronized(lock) { dirty }) save()
    }

    private fun save(): Unit = synchronized(lock) {
        val d = dir ?: run { dirty = false; return }
        val text = synchronized(lock) {
            dirty = false
            loaded().joinToString("\n")
        }
        runCatching {
            val target = File(d, FILE_NAME)
            val tmp = File(d, "$FILE_NAME.tmp")
            tmp.writeText(text)
            if (!tmp.renameTo(target)) error("rename failed")
        }.onFailure {
            synchronized(lock) { dirty = true }
            File(d, FILE_NAME).delete() // better forget the list than keep offering a hand-saved file
            Log.w(TAG, "Couldn't save $FILE_NAME: ${it.message}")
        }
    }

    private fun loaded(): LinkedHashSet<String> {
        hashes?.let { return it }
        val saved = runCatching {
            dir?.let { File(it, FILE_NAME) }?.takeIf { it.exists() }?.readLines()
        }.onFailure { Log.w(TAG, "Unreadable $FILE_NAME: ${it.message}") }.getOrNull().orEmpty()
        return saved.map { it.trim().lowercase() }.filterTo(LinkedHashSet()) { AutoMirrorRules.isHash(it) }.also { hashes = it }
    }
}
