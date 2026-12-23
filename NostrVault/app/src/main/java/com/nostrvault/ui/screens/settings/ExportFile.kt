package com.nostrvault.ui.screens.settings

import android.content.Context
import android.net.Uri
import java.io.File
import java.io.InputStream
import java.io.OutputStream

/**
 * The file an export was told to save to. The save picker returns either one it just made (empty) or one that was
 * already there, and that one may be the person's only good backup: a failed export leaves it as it was, and only
 * ever deletes an empty file.
 */
internal class ExportFile(
    private val read: () -> InputStream?,
    private val write: (mode: String) -> OutputStream?,
    private val delete: () -> Unit,
    private val newTemp: () -> File,
) {
    /** True for a file with nothing in it; null when it can't be read, so nobody knows what it holds. */
    private fun isEmpty(): Boolean? = runCatching { read()?.use { it.read() == -1 } }.getOrNull()

    /** Copies [from] in. When that fails partway, what was there before is put back. */
    fun save(from: File) {
        if (isEmpty() ?: error(UNREADABLE)) return saveNew(from)
        val old = newTemp()
        try {
            (read() ?: error(UNREADABLE)).use { input -> old.outputStream().use { input.copyTo(it) } }
            // "wt": a plain "w" can keep the end of a longer old file, which breaks the zip.
            val out = write("wt") ?: error(NOT_WRITTEN)
            try {
                out.use { o -> from.inputStream().use { it.copyTo(o) } }
            } catch (e: Exception) {
                runCatching { (write("wt") ?: error(NOT_WRITTEN)).use { o -> old.inputStream().use { it.copyTo(o) } } }
                    .onFailure { error(NOT_PUT_BACK) }
                throw e
            }
        } finally {
            old.delete()
        }
    }

    private fun saveNew(from: File) {
        val out = write("w") ?: error(NOT_WRITTEN)
        try {
            out.use { o -> from.inputStream().use { it.copyTo(o) } }
        } catch (e: Exception) {
            delete()
            throw e
        }
    }

    /** The export failed: an empty file the picker made goes, so it is never mistaken for a backup. */
    fun discardIfEmpty() {
        if (isEmpty() == true) delete()
    }

    companion object {
        const val UNREADABLE = "Couldn't check what that file already holds, so nothing was saved. Save under a new name."
        const val NOT_WRITTEN = "Could not write to destination"
        const val NOT_PUT_BACK = "The export failed partway and the file that was there may be damaged. Export again under a new name."

        fun of(context: Context, dest: Uri) = ExportFile(
            read = { context.contentResolver.openInputStream(dest) },
            write = { context.contentResolver.openOutputStream(dest, it) },
            // Best effort: a provider that refuses both deletes keeps it.
            delete = {
                val deleted = runCatching { android.provider.DocumentsContract.deleteDocument(context.contentResolver, dest) }
                    .getOrDefault(false)
                if (!deleted) runCatching { context.contentResolver.delete(dest, null, null) }
            },
            newTemp = { File.createTempFile("export-old", ".zip", context.cacheDir) },
        )
    }
}
