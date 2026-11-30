package com.nostrvault.relay

/**
 * What this app run knows about each relay it talks to: whether a socket to
 * it is up, since when, the last error, how fast the last handshake was, the
 * NIP-42 sign-in state and a short log (Relays page plan D-O8,
 * RESEARCH/NV_RELAYS_PAGE_PLAN_2026_11_29.md §2-§4).
 *
 * Many clients hold sockets to the same relay (feed, DM, lookups, posts), so a
 * relay is online while any of them is open; the log notes the relay going up
 * and down, not each socket. Kept in memory only, never sent anywhere.
 *
 * Free of Android types so plain unit tests can run it; not thread-safe on its
 * own ([com.nostrvault.service.RelayStatusRecorder] locks around it).
 */
class RelayStatusBook(
    private val clock: () -> Long = System::currentTimeMillis,
    private val maxRelays: Int = MAX_RELAYS,
) {
    enum class Link { OFFLINE, CONNECTING, ONLINE }

    /** NIP-42: never asked, asked (challenge seen), signed in, refused or not signed. */
    enum class SignIn { NOT_ASKED, ASKED, SIGNED_IN, REFUSED }

    /** The feed socket's own state, from FeedService.relayStates. */
    enum class FeedLink { NONE, CONNECTING, CONNECTED, RECONNECTING, DISCONNECTED }

    data class LogLine(val atMs: Long, val text: String, val repeats: Int = 1)

    data class RelayStatus(
        val key: String,
        val url: String,
        val link: Link = Link.OFFLINE,
        val openSockets: Int = 0,
        val connectedSinceMs: Long? = null,
        val lastError: String? = null,
        val lastErrorAtMs: Long? = null,
        /** Last socket handshake, dial to open, from this device. */
        val speedMs: Long? = null,
        val signIn: SignIn = SignIn.NOT_ASKED,
        /** The relay's words on a refused sign-in, or why it wasn't signed. */
        val signInDetail: String? = null,
        val feed: FeedLink = FeedLink.NONE,
        /** Oldest first, at most [LOG_LINES]. */
        val log: List<LogLine> = emptyList(),
        val touchedMs: Long = 0,
    )

    private val relays = LinkedHashMap<String, RelayStatus>()
    private val dialing = HashMap<String, Int>()

    fun snapshot(): Map<String, RelayStatus> = LinkedHashMap(relays)

    operator fun get(url: String): RelayStatus? = relays[key(url)]

    /** A socket to [url] started dialling. */
    fun dialing(url: String) = edit(url) { s ->
        val k = key(url)
        dialing[k] = (dialing[k] ?: 0) + 1
        if (s.link == Link.OFFLINE) s.copy(link = Link.CONNECTING) else s
    }

    /** A socket to [url] opened after [handshakeMs]. */
    fun opened(url: String, handshakeMs: Long?) = edit(url) { s ->
        undial(url)
        val now = clock()
        val first = s.openSockets == 0
        var next = s.copy(
            link = Link.ONLINE,
            openSockets = s.openSockets + 1,
            connectedSinceMs = if (first) now else s.connectedSinceMs,
            speedMs = handshakeMs?.takeIf { it >= 0 } ?: s.speedMs,
        )
        if (first) next = next.logged(now, handshakeMs?.let { "Connected · $it ms" } ?: "Connected")
        next
    }

    /** An open socket to [url] closed; [why] null for our own close. */
    fun closed(url: String, why: String?) = edit(url) { s ->
        if (s.openSockets == 0) return@edit s
        val left = s.openSockets - 1
        val now = clock()
        var next = s.copy(openSockets = left)
        if (why != null) next = next.copy(lastError = why, lastErrorAtMs = now)
        if (left == 0) {
            next = next.copy(link = if ((dialing[key(url)] ?: 0) > 0) Link.CONNECTING else Link.OFFLINE, connectedSinceMs = null)
            next = next.logged(now, if (why != null) "Dropped: $why" else "Closed")
        }
        next
    }

    /** A dial to [url] failed before it opened. */
    fun failed(url: String, why: String) = edit(url) { s ->
        undial(url)
        val now = clock()
        val link = when {
            s.openSockets > 0 -> Link.ONLINE
            (dialing[key(url)] ?: 0) > 0 -> Link.CONNECTING
            else -> Link.OFFLINE
        }
        s.copy(link = link, lastError = why, lastErrorAtMs = now).logged(now, "Not answering: $why")
    }

    /** A dial that never reached the socket (held, blocked, bad URL): no longer dialling. */
    fun dialDropped(url: String) = edit(url) { s ->
        undial(url)
        if (s.link == Link.CONNECTING && (dialing[key(url)] ?: 0) == 0 && s.openSockets == 0) s.copy(link = Link.OFFLINE) else s
    }

    fun notice(url: String, text: String) = edit(url) { s -> s.logged(clock(), "Notice: ${clip(text)}") }

    /** A REQ closed with a reason (a plain end without words is not logged). */
    fun subscriptionClosed(url: String, reason: String) = edit(url) { s ->
        if (reason.isBlank()) s else s.logged(clock(), "Closed: ${clip(reason)}")
    }

    fun postRefused(url: String, reason: String) = edit(url) { s ->
        s.logged(clock(), if (reason.isBlank()) "Post refused" else "Post refused: ${clip(reason)}")
    }

    /** The relay sent a NIP-42 challenge. */
    fun signInAsked(url: String) = edit(url) { s ->
        if (s.signIn == SignIn.NOT_ASKED) s.copy(signIn = SignIn.ASKED).logged(clock(), "Asked to sign in") else s
    }

    fun signedIn(url: String) = edit(url) { s ->
        if (s.signIn == SignIn.SIGNED_IN) s else s.copy(signIn = SignIn.SIGNED_IN, signInDetail = null).logged(clock(), "Signed in")
    }

    fun signInRefused(url: String, why: String) = edit(url) { s ->
        s.copy(signIn = SignIn.REFUSED, signInDetail = why).logged(clock(), "Sign-in refused: ${clip(why)}")
    }

    /** The feed's state for each relay, keyed however; relays missing from [states] have no feed socket. */
    fun feedStates(states: Map<String, FeedLink>) {
        val byKey = states.mapKeys { key(it.key) }
        for (k in relays.keys.toList()) {
            if (k !in byKey && relays[k]?.feed != FeedLink.NONE) relays[k] = relays.getValue(k).copy(feed = FeedLink.NONE)
        }
        for ((url, state) in states) edit(url) { it.copy(feed = state) }
    }

    private fun undial(url: String) {
        val k = key(url)
        val n = (dialing[k] ?: 0) - 1
        if (n > 0) dialing[k] = n else dialing.remove(k)
    }

    private inline fun edit(url: String, change: (RelayStatus) -> RelayStatus) {
        val k = key(url)
        if (k.isEmpty()) return
        val before = relays.remove(k) ?: RelayStatus(key = k, url = url.trim())
        relays[k] = change(before).copy(touchedMs = clock())
        trim()
    }

    /** Over [maxRelays]: forget the least recently touched relays with no open socket. */
    private fun trim() {
        if (relays.size <= maxRelays) return
        val it = relays.entries.iterator()
        while (relays.size > maxRelays && it.hasNext()) {
            val e = it.next()
            if (e.value.openSockets == 0 && (dialing[e.key] ?: 0) == 0) it.remove()
        }
    }

    private fun RelayStatus.logged(at: Long, text: String): RelayStatus = copy(log = addLogLine(log, text, at))

    companion object {
        const val LOG_LINES = 100
        /** A new line the same as one of the last [LOG_FOLD] lines folds into it. */
        const val LOG_FOLD = 5

        private val DIGITS = Regex("[0-9]+")

        /** Lines that differ only in their numbers ("Connected · 80 ms") count as the same line. */
        fun sameLine(a: String, b: String): Boolean = DIGITS.replace(a, "#") == DIGITS.replace(b, "#")

        /**
         * [log] with [text] added: a repeat of one of the last [LOG_FOLD] lines counts that line up and moves it to
         * the end, with the newest words and time, so a relay going round the same few lines (Connected, Dropped,
         * Not answering) keeps one line each. At most [LOG_LINES].
         */
        fun addLogLine(log: List<LogLine>, text: String, at: Long): List<LogLine> {
            for (i in log.indices.reversed().take(LOG_FOLD)) {
                if (sameLine(log[i].text, text)) {
                    return log.filterIndexed { j, _ -> j != i } + LogLine(at, text, log[i].repeats + 1)
                }
            }
            return (log + LogLine(at, text)).takeLast(LOG_LINES)
        }
        const val MAX_RELAYS = 300
        private const val MAX_TEXT = 300

        /** One spelling per relay, as [com.nostrvault.data.remote.LookupSocketPool.relayKey]. */
        fun key(url: String): String = url.trim().trimEnd('/').lowercase()

        private fun clip(text: String): String {
            val one = text.replace('\n', ' ').trim()
            return if (one.length > MAX_TEXT) one.take(MAX_TEXT) + "…" else one
        }
    }
}
