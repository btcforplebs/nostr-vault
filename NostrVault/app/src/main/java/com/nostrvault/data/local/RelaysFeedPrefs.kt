package com.nostrvault.data.local

import android.content.Context
import com.nostrvault.util.LocalHost
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import javax.inject.Inject
import javax.inject.Singleton

/**
 * The Relays feed's relay set, per account, on this device only (Logen
 * 6c1f5710: "per device"). Kept out of HavenConfig on purpose: CopySettings
 * copies the config to other devices, and nothing here is synced (no 10002,
 * no 30078). Plan §2c: SharedPreferences `feed_relays`, key `v1`, value
 * `{ "<hex>": { "selected": [...], "extra": [...] } }`. iOS
 * `RelaysFeedStore` (`feed.relays.v1`), web `nv-relays-feed`.
 */
@Singleton
class RelaysFeedPrefs @Inject constructor(@ApplicationContext context: Context) {
    private val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    private val _all = MutableStateFlow(RelaysFeedRelays.decode(prefs.getString(KEY, null)))
    /** Every account's set on this device, by hex pubkey. */
    val all: StateFlow<Map<String, RelaysFeedRelays.Entry>> = _all.asStateFlow()

    fun entry(account: String): RelaysFeedRelays.Entry = _all.value[account] ?: RelaysFeedRelays.Entry()

    fun save(account: String, entry: RelaysFeedRelays.Entry) {
        if (account.isEmpty()) return
        val next = _all.value + (account to entry.tidied())
        _all.value = next
        prefs.edit().putString(KEY, RelaysFeedRelays.encode(next)).apply()
    }

    companion object {
        const val PREFS = "feed_relays"
        const val KEY = "v1"
    }
}

/** The Relays feed's rules, kept apart from Android so they can be tested. Plan §2b. */
object RelaysFeedRelays {
    /** Sockets stay sane on a phone; the picker says "Up to 10 relays" when full. */
    const val MAX = 10

    /** What the picker shows under the paste field when an address is refused. */
    const val NOT_A_RELAY = "That isn't a relay address"

    @Serializable
    data class Entry(
        /** The relays the feed reads and a Relays-feed post goes to, in pick order. */
        val selected: List<String> = emptyList(),
        /** Relays pasted on this device, kept for the "Other relays" list. */
        val extra: List<String> = emptyList(),
    ) {
        /** Normalised, no repeats, at most [MAX] selected. */
        fun tidied(): Entry = Entry(
            selected = selected.mapNotNull(::normalize).distinct().take(MAX),
            extra = extra.mapNotNull(::normalize).distinct(),
        )
    }

    /** One row of "Your relays": a relay from the account's kind 10002. */
    data class Listed(val url: String, val read: Boolean, val write: Boolean)

    private val json = Json { ignoreUnknownKeys = true }

    fun encode(all: Map<String, Entry>): String = json.encodeToString(all)

    fun decode(raw: String?): Map<String, Entry> {
        if (raw.isNullOrBlank()) return emptyMap()
        return runCatching { json.decodeFromString<Map<String, Entry>>(raw) }
            .getOrDefault(emptyMap())
            .mapValues { it.value.tidied() }
    }

    /**
     * A typed or listed relay address in one form, or null when it isn't one:
     * trimmed, `wss://` added when there is no scheme, host lowercased, the
     * trailing `/` and any fragment dropped. `wss://` only, except `ws://` to
     * this phone (loopback), the one host Android lets the app reach in the
     * clear. `.onion` (no Tor client) and `.fips` (mesh, never DNS) are refused.
     */
    fun normalize(raw: String): String? {
        var text = raw.trim()
        if (text.isEmpty() || text.any { it.isWhitespace() }) return null
        text = text.substringBefore('#')
        if ("://" !in text) text = "wss://$text"
        val uri = runCatching { java.net.URI(text) }.getOrNull() ?: return null
        val scheme = uri.scheme?.lowercase() ?: return null
        if (uri.rawUserInfo != null) return null
        val host = uri.host?.lowercase()?.trim('[', ']')?.takeIf { it.isNotEmpty() } ?: return null
        if (host.endsWith(".onion") || host.endsWith(".fips")) return null
        when (scheme) {
            "wss" -> Unit
            "ws" -> if (!LocalHost.isLoopback(host)) return null
            else -> return null
        }
        val hostPart = if (host.contains(':')) "[$host]" else host
        val port = if (uri.port != -1) ":${uri.port}" else ""
        val path = (uri.rawPath ?: "").trimEnd('/')
        val query = uri.rawQuery?.let { "?$it" } ?: ""
        return "$scheme://$hostPart$port$path$query"
    }

    /**
     * "Your relays": the account's kind 10002 relays, read then write, in list
     * order, each once with its roles. The phone's own relays (loopback, the
     * desktop Vaults, the Mac relay) are left out: they aren't public relays.
     */
    fun listed(read: List<String>, write: List<String>, own: Collection<String>): List<Listed> {
        val ownSet = own.mapNotNull(::normalize).toSet()
        val reads = read.mapNotNull(::normalize).toSet()
        val writes = write.mapNotNull(::normalize).toSet()
        return (read + write).mapNotNull(::normalize).distinct()
            .filter { it !in ownSet && !isOnDevice(it) }
            .map { Listed(it, read = it in reads, write = it in writes) }
    }

    /**
     * "Other relays": pasted ones, plus any picked relay no longer in the
     * 10002 (the reader picked it, so it stays picked and moves here).
     */
    fun others(entry: Entry, listed: List<Listed>): List<String> {
        val inList = listed.mapTo(HashSet()) { it.url }
        return (entry.selected + entry.extra).distinct().filter { it !in inList }
    }

    /** Ticks or unticks [url]; null when ticking would pass [MAX]. */
    fun toggle(selected: List<String>, url: String): List<String>? = when {
        url in selected -> selected - url
        selected.size >= MAX -> null
        else -> selected + url
    }

    /** A pasted address added to "Other relays" and ticked when there is room. */
    fun add(entry: Entry, raw: String): Entry? {
        val url = normalize(raw) ?: return null
        val extra = if (url in entry.extra) entry.extra else entry.extra + url
        val selected = if (url in entry.selected || entry.selected.size >= MAX) entry.selected else entry.selected + url
        return Entry(selected, extra)
    }

    /** Forgets a pasted relay; it is unticked too. */
    fun forget(entry: Entry, url: String): Entry = Entry(entry.selected - url, entry.extra - url)

    /** The top bar chip: the one host, or how many. */
    fun chipLabel(selected: List<String>): String = when (selected.size) {
        0 -> "Choose relays"
        1 -> host(selected[0])
        else -> "${selected.size} relays"
    }

    /** "relay.primal.net" for "wss://relay.primal.net/". */
    fun host(url: String): String =
        runCatching { java.net.URI(url).host }.getOrNull()?.takeIf { it.isNotEmpty() }
            ?: url.substringAfter("://").trimEnd('/')

    private fun isOnDevice(url: String): Boolean =
        runCatching { java.net.URI(url).host }.getOrNull()?.let(LocalHost::isLoopback) == true
}
