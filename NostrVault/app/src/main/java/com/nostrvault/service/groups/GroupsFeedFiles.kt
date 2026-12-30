package com.nostrvault.service.groups

import android.util.Log
import com.nostrvault.data.model.groups.GroupsFeedPlaces
import com.nostrvault.service.FeedAtomicFile
import java.io.File
import java.security.MessageDigest
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject

/**
 * What the Groups feed keeps on this device: where each account last was, and
 * a relay's newest posts, so the next open draws at once. Every file starts
 * with the account's key and goes with the account ([forget]). Blocking: never
 * call it on the main thread.
 */
internal class GroupsFeedFiles(filesDir: File) {
    /** A relay's newest posts as it sent them; [floor]: none is missing among those at or after it (seconds). */
    @Serializable
    data class Posts(val floor: Long, val events: List<JsonObject>)

    private val dir = File(filesDir, FOLDER)

    fun places(account: String): GroupsFeedPlaces = read(account, PLACES) ?: GroupsFeedPlaces()
    fun save(places: GroupsFeedPlaces, account: String) = write(account, PLACES, json.encodeToString(places))

    fun posts(account: String, address: String): Posts? = read(account, short(address))
    fun save(posts: Posts, account: String, address: String) = write(account, short(address), json.encodeToString(posts))

    private inline fun <reified T> read(account: String, name: String): T? = synchronized(lock) {
        val file = file(account, name)
        if (account.isEmpty() || !file.exists()) null else runCatching { json.decodeFromString<T>(file.readText()) }.getOrNull()
    }

    private fun write(account: String, name: String, text: String): Unit = synchronized(lock) {
        // Removed while its feed was still open: nothing of it is written again.
        if (account.isEmpty() || account in removed) return
        runCatching { dir.mkdirs(); FeedAtomicFile.write(file(account, name), text) }
            .onFailure { Log.w("GroupsFeed", "not saved: ${it.message}") }
    }

    private fun file(account: String, name: String) = File(dir, "$account-$name.json")

    companion object {
        private const val FOLDER = "groups_feed"
        private const val PLACES = "places"
        private val json = Json { ignoreUnknownKeys = true }
        private val lock = Any()
        private val removed = HashSet<String>()

        private fun short(address: String): String =
            MessageDigest.getInstance("SHA-256").digest(address.toByteArray()).take(8).joinToString("") { "%02x".format(it) }

        /** The account was removed from this device: its files go with it. */
        fun forget(filesDir: File, account: String): Unit = synchronized(lock) {
            if (account.isEmpty()) return
            removed += account
            File(filesDir, FOLDER).listFiles { f -> f.name.startsWith("$account-") }?.forEach { it.delete() }
        }

        /** The account is in use, perhaps added back. */
        fun inUse(account: String): Unit = synchronized(lock) { removed -= account }
    }
}
