package com.nostrvault.service

/**
 * Walks one relay's stored messages newest to oldest, a page at a time. A relay
 * hands out only so many events per REQ (often 500), so one REQ without paging
 * silently leaves the older ones behind.
 *
 * A page can also hold messages that arrive while it is being read, and one of
 * those can carry an old date (NIP-17 sets them back by up to two days).
 * Starting the next page there would skip everything in between, so pages
 * overlap: by at least one message, and a quarter of the page. Each asks up to
 * and including the time it starts at, because several messages can share a
 * second and the page may have cut between them. Repeats are dropped by id
 * downstream. Only an empty page, or one that reached [since], ends the walk:
 * a short page proves nothing, as the relay's own cap is unknown.
 *
 * Plain Kotlin, so unit tests can run it. Apple twin: DMPageWalk.swift.
 */
internal class DMPageCursor(val since: Long? = null, until: Long? = null) {
    /** What the next page asks for; null for "from the newest". */
    var until: Long? = until
        private set
    var finished = false
        private set

    private val seen = HashSet<String>()

    // The page being read.
    private var count = 0
    private var hasNew = false
    private var oldest = Long.MAX_VALUE
    /**
     * Its times without any that a later one is above. Stored messages come
     * newest first, so a time followed by a higher one is not where the relay
     * had got to.
     */
    private val falling = ArrayList<Long>()

    /** The next event of the page, in the order the relay sent them. */
    fun arrived(id: String, at: Long) {
        // A new message, or a relay that ignores `until`: it doesn't move the walk.
        until?.let { if (at > it) return }
        count++
        if (seen.add(id)) hasNew = true
        oldest = minOf(oldest, at)
        while (falling.isNotEmpty() && falling.last() < at) falling.removeAt(falling.lastIndex)
        falling += at
    }

    /** The relay ended the page itself, with EOSE. */
    fun pageEnded() {
        if (finished) return
        val asked = until
        val next = when {
            count == 0 -> null
            // The last ones may have arrived just now: nothing after them says so.
            hasNew -> falling[maxOf(0, falling.size - 1 - maxOf(1, count / 4))]
            // All of it came before, so none arrived just now. The second we already asked for: step past it.
            oldest == asked -> oldest - 1
            else -> oldest
        }
        pageCut()
        if (next == null) { finished = true; return }
        until = next
        if (next < 0 || (since != null && next < since)) finished = true
    }

    /** The page got no EOSE and is asked for again: what came of it says nothing. */
    fun pageCut() {
        count = 0
        hasNew = false
        oldest = Long.MAX_VALUE
        falling.clear()
    }

    /** The REQ filter: [match] is the kinds and tag part, without braces. */
    fun filter(match: String, limit: Int): String = buildString {
        append('{').append(match)
        since?.let { append(",\"since\":").append(it) }
        until?.let { append(",\"until\":").append(it) }
        append(",\"limit\":").append(limit).append('}')
    }
}

/** The three things a DM read asks a relay for. */
internal enum class DMStream(val key: String) {
    NIP04_IN("04in"), NIP04_OUT("04out"), WRAPS("17");

    fun match(ownerHex: String): String = when (this) {
        NIP04_IN -> """"kinds":[4],"#p":["$ownerHex"]"""
        NIP04_OUT -> """"kinds":[4],"authors":["$ownerHex"]"""
        WRAPS -> """"kinds":[1059],"#p":["$ownerHex"]"""
    }
}
