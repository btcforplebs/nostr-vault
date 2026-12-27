package com.nostrvault.service

/**
 * Walks one relay's stored messages newest to oldest, a page at a time. A relay
 * hands out only so many events per REQ (often 500), so one REQ without paging
 * silently leaves the older ones behind.
 *
 * Each page asks up to and including the oldest time seen, because several
 * messages can share a second and the page may have cut between them; the
 * repeats are dropped by id downstream. Only an empty page, or one that
 * reached [since], ends the walk: a short page proves nothing, as the relay's
 * own cap is unknown.
 *
 * Plain Kotlin, so unit tests can run it.
 */
internal class DMPageCursor(val since: Long? = null, until: Long? = null) {
    /** What the next page asks for; null for "from the newest". */
    var until: Long? = until
        private set
    var finished = false
        private set

    /** Feed the created_at of every event of the page the relay just ended with EOSE. */
    fun pageEnded(times: List<Long>) {
        if (finished) return
        val asked = until
        // A relay that ignores `until` sends newer events again: they don't move the walk.
        val oldest = times.filter { asked == null || it <= asked }.minOrNull()
        if (oldest == null) {
            finished = true
            return
        }
        // The whole page sat in the second we already asked for: step past it.
        val next = if (asked != null && oldest >= asked) asked - 1 else oldest
        until = next
        if (next < 0 || (since != null && next < since)) finished = true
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
