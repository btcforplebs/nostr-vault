package com.nostrvault.ui.screens.settings

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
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
    /** The file from [newTemp] holds the whole old backup now. */
    private val onHeld: (File) -> Unit = {},
    /** The old backup may be damaged where it was: the copy stays, for the person to save. */
    private val onKept: (File) -> Unit = {},
    private val onDone: (File) -> Unit = { it.delete() },
) {
    /** True for a file with nothing in it; null when it can't be read, so nobody knows what it holds. */
    private fun isEmpty(): Boolean? = runCatching { read()?.use { it.read() == -1 } }.getOrNull()

    /** Copies [from] in. When that fails partway, what was there before is put back. */
    fun save(from: File) {
        if (isEmpty() ?: error(UNREADABLE)) return saveNew(from)
        val old = newTemp()
        var atRisk = false
        try {
            (read() ?: error(UNREADABLE)).use { input -> old.outputStream().use { input.copyTo(it); it.fd.sync() } }
            onHeld(old)
            atRisk = true
            try {
                overwrite(from)
            } catch (e: Exception) {
                // Opening it can fail before or after it was emptied, so look.
                if (!holds(old)) runCatching { overwrite(old) }.onFailure { error(NOT_PUT_BACK) }
                atRisk = false
                throw e
            }
            atRisk = false
        } finally {
            if (atRisk) onKept(old) else onDone(old)
        }
    }

    /** "wt": a plain "w" can keep the end of a longer old file, which breaks the zip. */
    private fun overwrite(from: File) =
        (write("wt") ?: error(NOT_WRITTEN)).use { o -> from.inputStream().use { it.copyTo(o) } }

    /** Whether the picked file still is, byte for byte, [copy]. False when it can't be read. */
    private fun holds(copy: File): Boolean = runCatching {
        read()?.buffered()?.use { a ->
            copy.inputStream().buffered().use { b ->
                var x: Int
                do { x = a.read(); if (x != b.read()) return@runCatching false } while (x != -1)
                true
            }
        } ?: false
    }.getOrDefault(false)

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
        const val NOT_PUT_BACK = "The export failed partway and the file that was there may be damaged. Tap Save the old backup to get it back."

        fun of(context: Context, dest: Uri, held: HeldBackups) = ExportFile(
            read = { context.contentResolver.openInputStream(dest) },
            write = { context.contentResolver.openOutputStream(dest, it) },
            // Best effort: a provider that refuses both deletes keeps it.
            delete = {
                val deleted = runCatching { android.provider.DocumentsContract.deleteDocument(context.contentResolver, dest) }
                    .getOrDefault(false)
                if (!deleted) runCatching { context.contentResolver.delete(dest, null, null) }
            },
            newTemp = held::start,
            onHeld = { held.complete(it, nameOf(context, dest)) },
            onKept = held::keep,
            onDone = held::discard,
        )

        private fun nameOf(context: Context, uri: Uri): String = runCatching {
            context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                ?.use { if (it.moveToFirst()) it.getString(0) else null }
        }.getOrNull() ?: HeldBackups.DEFAULT_NAME
    }
}
