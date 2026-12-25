package com.nostrvault.ui.screens.browser

import android.content.Context
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.nio.file.Files
import java.nio.file.StandardCopyOption

/**
 * The saved sites on disk: one JSON file in the app's no-backup folder, which Android leaves out of cloud backups
 * and phone-to-phone copies. Never on a relay, in sync or in a log. A file that won't read is never written over:
 * the list says so, and a new one starts only after the old file was moved aside (iOS/Mac: SavedSitesFile.swift).
 */
internal class SavedSitesFile(val file: File) {
    sealed interface Loaded {
        data class Sites(val sites: List<SavedSite>) : Loaded
        /** Damaged, from a newer version, or the disk said no. */
        data object Unreadable : Loaded
    }

    // No defaults and no unknown keys: a file this version doesn't fully know is not one it may rewrite.
    @Serializable
    private data class Contents(val version: Int, val sites: List<SavedSite>)

    fun load(): Loaded = try {
        if (Files.notExists(file.toPath())) Loaded.Sites(emptyList())
        else if (file.length() > MAX_BYTES) Loaded.Unreadable
        else {
            val contents = Json.decodeFromString<Contents>(file.readBytes().decodeToString(throwOnInvalidSequence = true))
            if (contents.version == VERSION && isSound(contents.sites)) Loaded.Sites(contents.sites) else Loaded.Unreadable
        }
    } catch (_: Exception) {
        Loaded.Unreadable
    }

    /** Every address is one the browser could have saved, each only once. */
    private fun isSound(sites: List<SavedSite>) =
        sites.all { SavedSite.addressFor(it.address) == it.address } &&
            sites.distinctBy { it.id }.size == sites.size && sites.distinctBy { it.address }.size == sites.size

    /** Written whole or not at all: to a second file first, on the disk, then in one move. */
    @Throws(IOException::class)
    fun save(sites: List<SavedSite>) {
        val bytes = Json.encodeToString(Contents.serializer(), Contents(VERSION, sites)).encodeToByteArray()
        if (bytes.size > MAX_BYTES) throw IOException("too many saved sites")
        Files.createDirectories(file.absoluteFile.parentFile!!.toPath())
        val next = File(file.path + ".tmp")
        try {
            FileOutputStream(next).use { it.write(bytes); it.fd.sync() }
            Files.move(next.toPath(), file.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
        } finally {
            next.delete()
        }
    }

    /** Moves a file that won't read out of the way, whole, and returns where it went. */
    @Throws(IOException::class)
    fun setAside(nowMs: Long = System.currentTimeMillis()): File {
        val stem = "saved_sites.unreadable-${nowMs / 1000}"
        var target = file.resolveSibling("$stem.json")
        var n = 2
        while (target.exists()) target = file.resolveSibling("$stem-${n++}.json")
        Files.move(file.toPath(), target.toPath())
        return target
    }

    companion object {
        private const val VERSION = 1
        private const val MAX_BYTES = 8 * 1024 * 1024

        fun of(context: Context) = SavedSitesFile(File(context.noBackupFilesDir, "saved_sites.json"))
    }
}
