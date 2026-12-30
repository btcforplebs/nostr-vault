package com.nostrvault.service

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import java.io.File

/**
 * How far each relay's messages have been read, per account, kept next to the
 * DM cache (`dm_reads_<hex>.json`).
 *
 * - [Relay.readTo]: when the last read of everything new ended completely. The
 *   next one starts there, however long the app was closed.
 * - [Relay.older] and [Relay.done]: the one full look back. A cut-off walk goes
 *   on from its page, and a relay counts as done only after it said so itself
 *   with an empty page; one that was silent or refused is asked again.
 *
 * The marks are only worth something together with the cache they describe:
 * no readable cache, no marks ([forget]).
 */
internal class DMReadMarks(private val file: File?, private val now: () -> Long = { System.currentTimeMillis() / 1000 }) {
    @Serializable
    data class Relay(
        val readTo: Long = 0,
        val older: Map<String, Long> = emptyMap(),
        val done: Set<String> = emptySet(),
    )

    @Serializable
    private data class Saved(
        /** When this phone first read this account's messages in full; see [quietBefore]. */
        val began: Long,
        val relays: Map<String, Relay> = emptyMap(),
        /** The account's own relay list was looked up fresh and all of it read ([DMService.readOwnListRelays]). */
        val ownListRead: Boolean = false,
    )

    private var saved = load()

    /** Relays read completely in this app run: they only need what came since. */
    private val readThisRun = HashMap<String, Long>()

    private fun load(): Saved = runCatching {
        file?.takeIf { it.exists() }?.let { json.decodeFromString<Saved>(it.readText()) }
    }.getOrNull() ?: Saved(began = now())

    @Synchronized fun of(url: String): Relay = saved.relays[DMReadAuth.relayKey(url)] ?: Relay()

    /**
     * Old messages the full look back brings are history, not news: nothing sent
     * more than a week before it began counts as unread.
     */
    val quietBefore: Long @Synchronized get() = saved.began - WEEK

    var ownListRead: Boolean
        @Synchronized get() = saved.ownListRead
        @Synchronized set(value) { change(saved.copy(ownListRead = value)) }

    /**
     * Where the next read of what's new on [url] starts: an hour before the last
     * complete one of this run; otherwise a week back, or further when the relay
     * was last read completely before that.
     */
    @Synchronized fun since(url: String): Long {
        readThisRun[DMReadAuth.relayKey(url)]?.let { return it - OVERLAP }
        val week = now() - WEEK
        val readTo = of(url).readTo
        return if (readTo > 0) minOf(week, readTo - OVERLAP) else week
    }

    /** Everything new on [url] up to [startedAt] was read. */
    @Synchronized fun readUpTo(url: String, startedAt: Long) {
        readThisRun[DMReadAuth.relayKey(url)] = startedAt
        edit(url) { it.copy(readTo = startedAt) }
    }

    @Synchronized fun older(url: String, stream: DMStream, until: Long) =
        edit(url) { it.copy(older = it.older + (stream.key to until)) }

    @Synchronized fun finished(url: String, stream: DMStream) =
        edit(url) { it.copy(older = it.older - stream.key, done = it.done + stream.key) }

    /** Everything new on [url] was read to the end at least once in this app run. */
    @Synchronized fun wasReadThisRun(url: String): Boolean = DMReadAuth.relayKey(url) in readThisRun

    fun isDone(url: String): Boolean = of(url).done.containsAll(ALL)

    /** The cache these marks describe is gone: everything is read again. */
    @Synchronized fun forget() {
        saved = Saved(began = now())
        readThisRun.clear()
        file?.delete()
    }

    private fun edit(url: String, how: (Relay) -> Relay) =
        change(saved.copy(relays = saved.relays + (DMReadAuth.relayKey(url) to how(of(url)))))

    private fun change(next: Saved) {
        saved = next
        val f = file ?: return
        runCatching {
            f.parentFile?.mkdirs()
            DMFiles.write(f, json.encodeToString(Saved.serializer(), next))
        }
    }

    companion object {
        const val WEEK = 7 * 24 * 60 * 60L
        const val OVERLAP = 60 * 60L
        private val ALL = DMStream.entries.map { it.key }
        private val json = Json { ignoreUnknownKeys = true }

        fun fileName(accountHex: String) = "dm_reads_$accountHex.json"
    }
}

/**
 * Whole-file writes that a kill can't leave half done: the old file stays until the new one is complete.
 * Nothing is written for a removed account ([DMAccountFiles]).
 */
internal object DMFiles {
    /** Files that can't be read and couldn't be set aside: nothing replaces them. */
    private val unread = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()

    fun mayReplace(file: File) = file.path !in unread

    /**
     * [file]'s text as [parse] reads it, or null when there is none. One that can't be read is not an empty one: it
     * is set aside under its own name, so what is saved from now on doesn't replace it, and [onUnreadable] is told.
     */
    fun <T> read(file: File, onUnreadable: () -> Unit, parse: (String) -> T): T? {
        if (!file.exists()) return null
        return try {
            parse(file.readText()).also { unread -= file.path }
        } catch (e: Exception) {
            android.util.Log.w("DMFiles", "${file.name.take(12)} unreadable, set aside: ${e.message}")
            val aside = File(file.parentFile, "${file.name}.unreadable-${System.currentTimeMillis()}")
            if (file.renameTo(aside)) unread -= file.path else unread += file.path
            onUnreadable()
            null
        }
    }

    fun write(file: File, text: String) = DMAccountFiles.unlessRemoved(file) {
        check(mayReplace(file)) { "${file.name} can't be read, and is kept" }
        val tmp = File(file.parentFile, file.name + ".tmp")
        tmp.writeText(text)
        if (!tmp.renameTo(file)) {
            tmp.delete()
            error("could not replace ${file.name}")
        }
    }
}
