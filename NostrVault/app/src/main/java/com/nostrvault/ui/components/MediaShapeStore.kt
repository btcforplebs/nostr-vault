package com.nostrvault.ui.components

import android.util.Log
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.io.File
import java.security.MessageDigest

/** From a very long screenshot to a wide banner (width / height); anything else counts as unknown. */
internal fun isMediaShape(ratio: Float): Boolean = ratio in 0.05f..10f

/**
 * The shapes (width / height) of pictures and clips seen before, kept on disk
 * so a post is laid out at its final height after a restart too. Only the
 * newest [MAX_ENTRIES] are kept, and a link is stored as a short hash, so the
 * file doesn't list what was looked at. Read and written on [scope], one at a
 * time; a missing, damaged or oversized file reads as nothing known. iOS:
 * `MediaShapeStore.swift`.
 *
 * One line per picture: hash, shape, and when it was last seen (Unix seconds,
 * used only to drop the oldest).
 */
internal class MediaShapeStore(
    private val file: File,
    private val scope: CoroutineScope,
    private val saveDelayMs: Long = 2_000,
) {
    private class Entry(val ratio: Float, val at: Long)

    private val lock = Any()
    private var entries = HashMap<String, Entry>()
    /** Goes up on [forget]: a load or save begun before it does nothing. */
    private var generation = 0
    private var saving: Job? = null
    /** Holds the file. */
    private val disk = Mutex()

    /** Reads what earlier runs saved. A save waits for it, so a new shape never replaces the whole file. */
    val loading: Job = scope.launch {
        disk.withLock {
            val read = read()
            synchronized(lock) {
                // What was seen since the launch is newer than the file.
                if (generation == 0) entries = HashMap(read + entries)
            }
        }
    }

    fun get(url: String): Float? = synchronized(lock) { if (entries.isEmpty()) null else entries[key(url)]?.ratio }

    fun put(url: String, ratio: Float) {
        if (!isMediaShape(ratio)) return
        synchronized(lock) {
            entries[key(url)] = Entry(ratio, System.currentTimeMillis() / 1000)
            // One write a moment after the first new shape, so a screenful is one write.
            if (saving == null) saving = generation.let { mine -> scope.launch { save(mine) } }
        }
    }

    private suspend fun save(mine: Int) {
        delay(saveDelayMs)
        loading.join()
        disk.withLock {
            val kept = synchronized(lock) {
                if (generation != mine) return
                saving = null
                prune()
                entries.entries.map { "${it.key} ${it.value.ratio} ${it.value.at}" }
            }
            write(kept.joinToString("\n"))
        }
    }

    /** Factory Reset: forgets every shape and removes the file. A load or save under way brings nothing back. */
    suspend fun forget() {
        synchronized(lock) {
            generation++
            entries = HashMap()
            saving = null
        }
        disk.withLock {
            file.delete()
            File(file.path + ".part").delete()
        }
    }

    /** Tests: waits for the save that is due. */
    internal suspend fun settle() {
        synchronized(lock) { saving }?.join()
    }

    private fun prune() {
        if (entries.size <= MAX_ENTRIES) return
        entries = entries.entries.sortedByDescending { it.value.at }.take(MAX_ENTRIES).associateTo(HashMap()) { it.key to it.value }
    }

    private fun read(): Map<String, Entry> = try {
        if (!file.isFile || file.length() > MAX_FILE_BYTES) emptyMap() else {
            file.readLines().mapNotNull(::parse).sortedByDescending { it.second.at }.take(MAX_ENTRIES).toMap()
        }
    } catch (e: Exception) {
        emptyMap()
    }

    private fun parse(line: String): Pair<String, Entry>? {
        val parts = line.split(' ')
        if (parts.size != 3) return null
        val ratio = parts[1].toFloatOrNull()?.takeIf(::isMediaShape) ?: return null
        return parts[0] to Entry(ratio, parts[2].toLongOrNull() ?: return null)
    }

    private fun write(text: String) {
        val part = File(file.path + ".part")
        try {
            file.parentFile?.mkdirs()
            part.writeText(text)
            if (!part.renameTo(file)) part.delete()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Log.w("MediaShapeStore", "shapes not saved: ${e.javaClass.simpleName}")
            part.delete()
        }
    }

    companion object {
        const val FILE_NAME = "media_shapes.txt"
        const val MAX_ENTRIES = 5_000
        /** Far above what [MAX_ENTRIES] takes; anything bigger isn't our file. */
        const val MAX_FILE_BYTES = 2_000_000L

        fun key(url: String): String =
            MessageDigest.getInstance("SHA-256").digest(url.toByteArray()).take(8).joinToString("") { "%02x".format(it) }
    }
}
