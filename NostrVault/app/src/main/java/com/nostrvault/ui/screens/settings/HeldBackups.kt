package com.nostrvault.ui.screens.settings

import java.io.File
import java.util.UUID

/** The old backup an export was replacing when it broke off, and the name its file had. */
data class HeldBackup(val zip: File, val name: String)

/**
 * Copies of the backups an export is about to replace, in app storage ([dir], not the cache, which Android may
 * empty). One stays when the export couldn't put the old file back, or the app was closed while it was writing; the
 * page then offers it ([HeldBackupCard]). A copy counts once its note, the old file's name, is written beside it.
 */
class HeldBackups(private val dir: File) {
    /** Copies the running export still needs: not offered, not cleared. */
    private val inUse = mutableSetOf<File>()

    private fun note(zip: File) = File(zip.path + ".name")

    @Synchronized fun start(): File {
        dir.mkdirs()
        return File(dir, "${UUID.randomUUID()}.zip").also { inUse += it }
    }

    /** [zip] now holds the whole old backup. */
    fun complete(zip: File, name: String) = note(zip).writeText(name)

    /** The export is over and [zip] is still needed. */
    @Synchronized fun keep(zip: File) { inUse -= zip }

    @Synchronized fun discard(zip: File) {
        inUse -= zip
        note(zip).delete()
        zip.delete()
    }

    /** The oldest one kept, clearing any whose copy never finished: that export hadn't touched its file yet. */
    @Synchronized fun oldest(): HeldBackup? {
        val zips = dir.listFiles().orEmpty().filter { it.name.endsWith(".zip") && it !in inUse }
        val (kept, halfMade) = zips.partition { note(it).exists() }
        halfMade.forEach { it.delete() }
        return kept.minByOrNull { it.lastModified() }
            ?.let { HeldBackup(it, note(it).readText().ifBlank { DEFAULT_NAME }) }
    }

    companion object {
        const val DEFAULT_NAME = "nostrvault-backup.zip"
    }
}
