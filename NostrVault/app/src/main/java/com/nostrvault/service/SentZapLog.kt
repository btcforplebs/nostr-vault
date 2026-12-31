package com.nostrvault.service

import android.content.Context
import android.util.Log
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.ZapDay
import com.nostrvault.util.Bolt11
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import java.io.File
import java.util.concurrent.atomic.AtomicInteger
import javax.inject.Inject
import javax.inject.Singleton
import kotlin.math.abs

/**
 * The zaps each account sent from this phone, for the dashboard: when, how
 * many sats, and the payment hash. Written only once a zap is known to be
 * paid. Kept 48 hours, in the app's own folder (outside Android's backup),
 * one file per account that goes when the account is removed ([forget]).
 * Never published, and never written to a log or a report.
 */
@Singleton
class SentZapLog internal constructor(
    private val filesDir: File,
    /** Whether an account is on this phone: nothing is written for one that was removed. */
    private val isHere: (hex: String) -> Boolean,
    private val disk: CoroutineDispatcher = Dispatchers.IO,
    private val now: () -> Long = { System.currentTimeMillis() / 1000 },
) {
    @Inject constructor(@ApplicationContext context: Context, configStore: ConfigStore) : this(
        context.filesDir, isHere = { DMAccountFiles.isListed(it, configStore.config.value) },
    )

    @Serializable
    private data class Entry(val at: Long, val sats: Long, val hash: String)

    private val scope = CoroutineScope(SupervisorJob() + disk)
    private val written = AtomicInteger()

    /** Goes up with every zap written, so the dashboard knows its number is old. */
    val version: Int get() = written.get()

    /** [account] paid [invoice] as a zap. Returns at once; leaving the screen doesn't stop the write. */
    fun paid(account: String, invoice: String, sats: Long) {
        // Without its hash a zap could be counted twice, next to its receipt. Every real invoice has one.
        val hash = Bolt11.paymentHash(invoice) ?: return
        val entry = Entry(now(), sats, hash)
        scope.launch {
            synchronized(lock) {
                // Looked at under the lock: the account leaves the list before [forget] runs.
                if (!HEX.matches(account) || !isHere(account)) return@launch
                write(file(account), read(file(account)).filterNot { it.hash == hash } + entry)
            }
            written.incrementAndGet()
        }
    }

    /** What [account] sent at or after [since] (Unix seconds). Drops everybody's entries past 48 hours on the way. */
    suspend fun sent(account: String, since: Long): List<ZapDay.Logged> = withContext(disk) {
        synchronized(lock) {
            File(filesDir, FOLDER).listFiles { f -> f.name.endsWith(".json") }.orEmpty().forEach { f ->
                val all = read(f)
                if (all.isEmpty() || all.any { !it.isKept() }) write(f, all)
            }
            if (!HEX.matches(account)) emptyList() else read(file(account)).filter { it.isKept() && it.at >= since }
        }.map { ZapDay.Logged(it.hash, it.sats, it.at) }
    }

    private fun Entry.isKept() = abs(now() - at) <= KEEP_SECONDS

    private fun file(account: String) = File(File(filesDir, FOLDER), "$account.json")

    private fun read(file: File): List<Entry> =
        if (!file.exists()) emptyList() else runCatching { Json.decodeFromString<List<Entry>>(file.readText()) }.getOrDefault(emptyList())

    private fun write(file: File, entries: List<Entry>) {
        val kept = entries.filter { it.isKept() }
        runCatching {
            if (kept.isEmpty()) file.delete() else { file.parentFile?.mkdirs(); FeedAtomicFile.write(file, Json.encodeToString(kept)) }
        }.onFailure { Log.w("SentZapLog", "not saved: ${it.javaClass.simpleName}") }
    }

    companion object {
        internal const val FOLDER = "zaps_sent"
        const val KEEP_SECONDS = 48L * 60 * 60
        private val HEX = Regex("[0-9a-f]{64}")
        private val lock = Any()

        /** [hex] was removed from this phone. */
        fun forget(filesDir: File, hex: String): Unit = synchronized(lock) {
            if (!HEX.matches(hex)) return
            File(filesDir, FOLDER).listFiles { f -> f.name.startsWith(hex) }?.forEach { it.delete() }
        }
    }
}
