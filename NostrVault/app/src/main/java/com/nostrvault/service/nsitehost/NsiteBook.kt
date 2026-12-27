package com.nostrvault.service.nsitehost

import com.nostrvault.service.FeedAtomicFile
import java.io.File
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json

/** One signed version of a site: its manifest event and the files it names. */
@Serializable
data class NsiteVersion(val id: String, val createdAt: Long, val paths: Map<String, String>) {
    /** NIP-01's order for replaceable events: later wins, then the lower id. */
    fun isNewerThan(other: NsiteVersion): Boolean =
        if (createdAt != other.createdAt) createdAt > other.createdAt else id < other.id
}

/** One site this phone lists. */
@Serializable
data class NsiteSite(
    /** The account that signed it, hex. */
    val account: String,
    /** The `d` tag; empty for the root site. Never changes, nor does [port]. */
    val d: String,
    val name: String,
    val port: Int,
    /** The owner's switch. After a restart it starts the site again only with [NsiteBook.startWithApp]. */
    val on: Boolean = false,
    val version: NsiteVersion,
    /** All its files together, 0 when not known. */
    val bytes: Long = 0,
) {
    val key: String get() = NsiteBook.key(account, d)
}

/** Every site on this phone, with its port and switch. The iPhone's `NsiteBook`; each change gives a new book. */
@Serializable
data class NsiteBook(
    val sites: List<NsiteSite> = emptyList(),
    /** Which site each port was given to. Never taken back: an old link must never open another site. */
    val ports: Map<String, Int> = emptyMap(),
    /** "Start my sites when Nostr Vault opens". */
    val startWithApp: Boolean = false,
) {
    fun site(key: String): NsiteSite? = sites.firstOrNull { it.key == key }

    /** Adds a site, off. The same book when it is already listed or no port is left. */
    fun add(account: String, d: String, name: String, version: NsiteVersion): NsiteBook {
        val key = key(account, d)
        if (site(key) != null) return this
        val port = ports[key] ?: freePort(root = d.isEmpty()) ?: return this
        return copy(sites = sites + NsiteSite(account, d, name, port, version = version), ports = ports + (key to port))
    }

    /** 8080 for the first root site, else the next number no site has ever had. */
    private fun freePort(root: Boolean): Int? {
        if (root && NsiteHostLogic.ROOT_PORT !in ports.values) return NsiteHostLogic.ROOT_PORT
        val range = NsiteHostLogic.NAMED_PORTS
        val next = ports.values.filter { it in range }.maxOrNull()?.plus(1) ?: range.first
        return next.takeIf { it in range }
    }

    fun edit(key: String, change: (NsiteSite) -> NsiteSite): NsiteBook =
        copy(sites = sites.map { if (it.key == key) change(it) else it })

    /** Takes a deleted site off the list. Its port stays its own: an old link must never open another site. */
    fun remove(key: String): NsiteBook = copy(sites = sites.filter { it.key != key })

    /**
     * Turning it on starts from what is on now ([running]): a switch left on in an earlier run, shown as off since,
     * must not come up by surprise.
     */
    fun withStart(start: Boolean, running: Set<String>): NsiteBook =
        if (start) copy(startWithApp = true, sites = sites.map { it.copy(on = it.key in running) }) else copy(startWithApp = false)

    /** The sites to start as the app opens: none unless the owner asked. */
    val toStart: List<NsiteSite> get() = if (startWithApp) sites.filter { it.on }.take(NsiteHostLogic.MAX_ON) else emptyList()

    companion object {
        fun key(account: String, d: String): String = "$account:$d"
    }
}

/** The book on disk. A file that is there but can't be read is never written over: that would hand its ports out again. */
class NsiteBookFile(private val file: File) {
    /** Throws when the file is there and can't be read. */
    fun load(): NsiteBook = if (file.exists()) json.decodeFromString(NsiteBook.serializer(), file.readText()) else NsiteBook()

    fun save(book: NsiteBook) = FeedAtomicFile.write(file, json.encodeToString(NsiteBook.serializer(), book))

    companion object {
        private val json = Json { ignoreUnknownKeys = true; encodeDefaults = true }
        const val UNREADABLE = "Nostr Vault can't read its saved list of sites, so hosting is off."
        const val NOT_SAVED = "Nostr Vault couldn't save this change to your list of sites."
    }
}
