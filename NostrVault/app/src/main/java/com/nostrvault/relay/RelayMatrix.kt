package com.nostrvault.relay

/**
 * The relay matrix: every relay the owner uses, one row each, and the jobs it
 * does. Each job is still its own list underneath, so every feature that reads
 * a list keeps working:
 *
 * - Read: [HavenConfig.feedRelays] ([HavenConfig.readRelays])
 * - Write: [HavenConfig.blastrRelays] ([HavenConfig.writeRelays])
 * - DMs: [HavenConfig.dmRelays] (published as kind 10050)
 * - Search: [HavenConfig.searchRelays]
 * - Import: [HavenConfig.importSeedRelays]
 *
 * Read and Write together are the public relay list (kind 10002). Mirrors
 * iOS `RelayMatrix`. The words on screen (Logen 2026-11-29, outbox plan §2):
 * Read is "Mentions" (Inbox), Write "My posts" (Outbox), DMs "Messages".
 */
object RelayMatrix {

    /** [column] is the grid's narrow header; [tag] the Nostr name, shown in Advanced only. */
    enum class Job(val title: String, val detail: String, val column: String, val tag: String? = null) {
        READ("Mentions", "Where people reach you with replies and tags.", "Mentions", "Inbox"),
        WRITE("My posts", "Where your posts are published. Others read you here.", "Posts", "Outbox"),
        DMS("Messages", "Where private messages arrive.", "Messages", "DM inbox"),
        SEARCH("Search", "Where the app looks things up. This device only.", "Search"),
        IMPORT("Import", "Copies your older posts into your Vault. This device only.", "Import"),
    }

    /**
     * The recommended relays (Logen 2026-11-29): My posts, Mentions and
     * Messages each on relay.primal.net and relay.btcforplebs.com, both of
     * which take posts from strangers (outbox plan §5.3). Never damus (it
     * bans this house's IP) and never nos.lol.
     */
    val recommendedRelays = listOf(
        "wss://relay.primal.net",
        "wss://relay.btcforplebs.com",
    )

    fun isRecommended(url: String): Boolean = recommendedRelays.any { key(it) == key(url) }

    /**
     * The relays in [urls] with no speed yet. An edit probes only these, so
     * the rows already timed keep their dots instead of all going grey.
     */
    fun needingProbe(urls: List<String>, known: Set<String>): List<String> =
        urls.filter { it.isNotEmpty() && key(it) !in known }

    /** The lists the matrix edits, as stored. */
    data class Lists(
        val read: List<String>,
        val write: List<String>,
        val dms: List<String>,
        val search: List<String>,
        val import: List<String>,
    ) {
        operator fun get(job: Job): List<String> = when (job) {
            Job.READ -> read
            Job.WRITE -> write
            Job.DMS -> dms
            Job.SEARCH -> search
            Job.IMPORT -> import
        }

        fun with(job: Job, list: List<String>): Lists = when (job) {
            Job.READ -> copy(read = list)
            Job.WRITE -> copy(write = list)
            Job.DMS -> copy(dms = list)
            Job.SEARCH -> copy(search = list)
            Job.IMPORT -> copy(import = list)
        }
    }

    data class Row(val url: String, val jobs: Set<Job>) {
        val id: String get() = key(url)
        fun has(job: Job) = job in jobs
    }

    /**
     * Two spellings of one relay compare equal: case, whitespace, trailing slashes and the scheme's
     * default port (`wss://x:443` is `wss://x`, `ws://x:80` is `ws://x`) are ignored.
     */
    fun key(url: String): String {
        val k = DMInbox.normalizedRelayURL(url).lowercase()
        val port = when {
            k.startsWith("wss://") -> ":443"
            k.startsWith("ws://") -> ":80"
            else -> return k
        }
        val scheme = k.substringBefore("://") + "://"
        val rest = k.substring(scheme.length)
        val end = rest.indexOfFirst { it == '/' || it == '?' || it == '#' }.let { if (it < 0) rest.length else it }
        val host = rest.substring(0, end)
        if (!host.endsWith(port) || host.length == port.length) return k
        return (scheme + host.removeSuffix(port) + rest.substring(end)).trimEnd('/')
    }

    /** The lists as this config stores them. Read is the wizard's inbox list until a feed list is set. */
    fun lists(config: HavenConfig): Lists = Lists(
        read = config.feedRelays ?: config.activeInboxRelays,
        write = config.blastrRelays,
        dms = config.dmRelays,
        search = config.activeSearchRelays,
        import = config.importSeedRelays,
    )

    /** Writes the lists back. Search goes back to "defaults" (null) when it equals them. */
    fun applying(lists: Lists, to: HavenConfig): HavenConfig = to.copy(
        feedRelays = lists.read,
        blastrRelays = lists.write,
        dmRelays = lists.dms,
        searchRelays = lists.search.takeUnless { to.searchRelays == null && it == to.activeSearchRelays },
        importSeedRelays = lists.import,
    )

    /**
     * One row per relay, in the order relays first appear across the jobs
     * (Read, Write, DMs, Search, Import). [pinned] (the owner's own relay and
     * its DM inbox) is left out: it has its own row.
     */
    fun rows(lists: Lists, pinned: List<String> = emptyList()): List<Row> {
        val pinnedKeys = pinned.filter { it.isNotBlank() }.map(::key).toSet()
        val order = mutableListOf<String>()
        val firstSpelling = HashMap<String, String>()
        val jobs = HashMap<String, MutableSet<Job>>()
        for (job in Job.entries) {
            for (raw in lists[job]) {
                val url = DMInbox.normalizedRelayURL(raw)
                if (url.isEmpty()) continue
                val k = key(url)
                if (k in pinnedKeys) continue
                if (k !in firstSpelling) {
                    firstSpelling[k] = url
                    order.add(k)
                }
                jobs.getOrPut(k) { mutableSetOf() }.add(job)
            }
        }
        return order.map { Row(firstSpelling.getValue(it), jobs[it].orEmpty()) }
    }

    /** Turns one job on or off for one relay. Off removes every spelling; on appends it once. */
    fun setting(job: Job, on: Boolean, url: String, lists: Lists): Lists {
        val k = key(url)
        val present = lists[job].any { key(it) == k }
        return when {
            on && present -> lists
            on -> lists.with(job, lists[job] + DMInbox.normalizedRelayURL(url))
            else -> lists.with(job, lists[job].filter { key(it) != k })
        }
    }

    /** Takes a relay out of every job. */
    fun removing(url: String, lists: Lists): Lists =
        Job.entries.fold(lists) { acc, job -> setting(job, false, url, acc) }

    /** A relay added from the + button starts with Read and Write. */
    fun adding(url: String, lists: Lists): Lists =
        listOf(Job.READ, Job.WRITE).fold(lists) { acc, job -> setting(job, true, url, acc) }

    /** What someone typed, as a relay URL, or null when it can't be one. */
    fun relayURL(typed: String): String? {
        var url = typed.trim()
        if (url.isEmpty() || url.contains(' ')) return null
        val lower = url.lowercase()
        if (!lower.startsWith("wss://") && !lower.startsWith("ws://")) {
            if (lower.contains("://")) return null
            url = "wss://$url"
        }
        url = DMInbox.normalizedRelayURL(url)
        val host = url.substringAfter("://").substringBefore('/').substringBefore(':')
        return if (host.isEmpty()) null else url
    }

    /** The warnings (outbox plan §2): [title] is the first sentence, [detail] the rest. */
    sealed class Problem(val title: String, val detail: String, val broken: Boolean = true) {
        data object NoWrite : Problem("No relay for your posts.", "Turn one on, or nobody can read what you post.")
        data object NoRead : Problem("No relay for mentions.", "Replies and tags from other people won't reach you.")
        data object NoDMs : Problem("No relay for messages.", "People can't send you private messages.")
        data object OneRead : Problem("Only one relay for mentions.", "Add a second, so replies still reach you if it goes down.", broken = false)
        data object OneDM : Problem("Only one relay for messages.", "Add a second, so messages still arrive if it goes down.", broken = false)
        data object ManyWrite : Problem("More than $MAX_POST_RELAYS relays for your posts.", "Other apps only check a few; 2 or 3 is plenty.", broken = false)
        data object NoSearch : Problem("No relay for search.", "Search won't find people or posts.")
        data class Unreachable(val key: String) :
            Problem("${label(key)} isn't answering", "It didn't answer just now. Remove it if it stays down.")
    }

    /** More My posts relays than this gets a warning: readers only try a few. */
    const val MAX_POST_RELAYS = 4

    /** Problems with the lists, worst first. [ownDMInbox] counts as a DM relay. */
    fun problems(lists: Lists, ownDMInbox: String, unreachable: List<String>): List<Problem> = buildList {
        fun count(list: List<String>) = list.map { key(it) }.filter { it.isNotEmpty() }.toSet().size
        val read = count(lists.read)
        val write = count(lists.write)
        val dms = DMInbox.merged(ownDMInbox, lists.dms).size
        if (write == 0) add(Problem.NoWrite)
        if (read == 0) add(Problem.NoRead)
        if (dms == 0) add(Problem.NoDMs)
        if (read == 1) add(Problem.OneRead)
        if (dms == 1) add(Problem.OneDM)
        if (write > MAX_POST_RELAYS) add(Problem.ManyWrite)
        if (count(lists.search) == 0) add(Problem.NoSearch)
        unreachable.forEach { add(Problem.Unreachable(it)) }
    }

    fun labels(urls: List<String>): String = urls.joinToString(", ") { label(it) }

    // Never connect

    /** Blocks [url]: out of every job, into [blocked] once. */
    fun blocking(url: String, lists: Lists, blocked: List<String>): Pair<Lists, List<String>> {
        val k = key(url)
        val newBlocked = if (blocked.any { key(it) == k }) blocked else blocked + DMInbox.normalizedRelayURL(url)
        return removing(url, lists) to newBlocked
    }

    fun unblocking(url: String, blocked: List<String>): List<String> {
        val k = key(url)
        return blocked.filter { key(it) != k }
    }

    // Recommended

    /**
     * Well-known public relays, timed for "Fastest from this device". Same as
     * iOS. nos.lol, nostr.mom and offchain.pub left on 2026-10-12 ([DeadRelays]);
     * damus on 2026-11-29 (Logen: never suggested).
     */
    val wellKnownRelays = listOf(
        "wss://relay.primal.net",
        "wss://relay.snort.social",
        "wss://relay.btcforplebs.com",
        "wss://relay.nostrcheck.me",
        "wss://nostr.oxtr.dev",
        "wss://relay.nostr.net",
        "wss://nostr.bitcoiner.social",
    )

    data class FollowSuggestion(val url: String, val follows: Int)

    private fun taken(lists: Lists, blocked: List<String>, pinned: List<String>): Set<String> =
        (Job.entries.flatMap { lists[it] } + blocked + pinned).filter { it.isNotBlank() }.map(::key).toSet()

    /**
     * Relays the follows write to (their kind 10002 write relays), most used
     * first, leaving out relays already in a job, blocked ones and ones no
     * other client can reach. A relay needs [minimumFollows] follows.
     */
    fun followSuggestions(
        follows: List<String>,
        outbox: Map<String, List<String>>,
        lists: Lists,
        blocked: List<String>,
        pinned: List<String> = emptyList(),
        minimumFollows: Int = 2,
        limit: Int = 8,
    ): List<FollowSuggestion> {
        val taken = taken(lists, blocked, pinned)
        val counts = HashMap<String, Int>()
        val spelling = HashMap<String, String>()
        for (pubkey in follows.toSet()) {
            val seen = HashSet<String>()
            for (raw in outbox[pubkey].orEmpty()) {
                val url = DMInbox.normalizedRelayURL(raw)
                val k = key(url)
                if (!isPublicRelay(url) || k in taken || !seen.add(k)) continue
                counts[k] = (counts[k] ?: 0) + 1
                spelling.putIfAbsent(k, url)
            }
        }
        return counts.entries
            .filter { it.value >= minimumFollows }
            .sortedWith(compareByDescending<Map.Entry<String, Int>> { it.value }.thenBy { it.key })
            .take(limit)
            .map { FollowSuggestion(spelling.getValue(it.key), it.value) }
    }

    fun followsWithRelayLists(follows: List<String>, outbox: Map<String, List<String>>): Int =
        follows.toSet().count { outbox[it].orEmpty().isNotEmpty() }

    /** The fastest relays that answered, quickest first; [milliseconds] is keyed by [key]. */
    fun fastest(
        candidates: List<String>,
        milliseconds: Map<String, Int>,
        lists: Lists,
        blocked: List<String>,
        pinned: List<String> = emptyList(),
        limit: Int = 5,
    ): List<String> {
        val taken = taken(lists, blocked, pinned)
        return candidates
            .map(DMInbox::normalizedRelayURL)
            .filter { key(it) !in taken && milliseconds[key(it)] != null }
            .distinctBy(::key)
            .sortedWith(compareBy<String> { milliseconds.getValue(key(it)) }.thenBy { it })
            .take(limit)
    }

    /** A relay any client could reach: wss, a real host, not loopback, private or Tor. */
    fun isPublicRelay(url: String): Boolean {
        if (!url.lowercase().startsWith("wss://")) return false
        val host = url.substringAfter("://").substringBefore('/').substringBefore(':').lowercase()
        if (!host.contains('.') || host == "localhost" || host.endsWith(".onion") || host.endsWith(".local")) return false
        if (listOf("127.", "10.", "192.168.", "0.", "169.254.").any { host.startsWith(it) }) return false
        if (host.startsWith("172.") && host.split('.').getOrNull(1)?.toIntOrNull() in 16..31) return false
        return true
    }

    /** The host, for a compact label: "wss://relay.primal.net/" → "relay.primal.net". */
    fun label(url: String): String =
        DMInbox.normalizedRelayURL(url).replaceFirst(Regex("^wss?://", RegexOption.IGNORE_CASE), "")
}

/**
 * The owner's Never connect list, readable from any thread. [ConfigStore]
 * points [source] at its config; [com.nostrvault.data.remote.WebSocketClient]
 * and the search sockets refuse to connect to anything on it. A blocked relay
 * with no path blocks every path on that host and port. Relays that aren't
 * public (loopback, LAN, Tor) are never blocked: the app's own relay lives there.
 */
object RelayBlocklist {
    @Volatile
    var source: () -> List<String> = { emptyList() }

    fun isBlocked(url: String, blocked: List<String> = source()): Boolean {
        if (blocked.isEmpty()) return false
        val k = RelayMatrix.key(url)
        val authority = authorityOf(k)
        return blocked.any { entry ->
            val b = RelayMatrix.key(entry)
            RelayMatrix.isPublicRelay(b) && (b == k || (pathOf(b).isEmpty() && authorityOf(b) == authority))
        }
    }

    private fun authorityOf(key: String) = key.substringAfter("://").substringBefore('/')
    private fun pathOf(key: String) = key.substringAfter("://").substringAfter('/', "")
}
