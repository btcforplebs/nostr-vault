package com.nostrvault.service

import com.nostrvault.relay.DMInbox

/**
 * Where a private message (NIP-17 gift wrap, or a NIP-04 kind 4) is sent:
 * the recipient's message inbox (kind 10050); if they published none, the
 * inbox in their relay list (10002 read); failing both, your own write
 * relays. At most [MAX] relays, the same on every platform (iOS
 * DMService+Publishing.swift, web net/dms.js). Someone else's loopback
 * relay is this phone's own, so it is never used.
 */
object DMSendRelays {
    /** Message inbox relays per send. */
    const val MAX = 3

    fun pick(dmInbox: List<String>?, inbox: List<String>?, ownWrite: List<String>): List<String> {
        reachable(dmInbox.orEmpty()).let { if (it.isNotEmpty()) return it }
        reachable(inbox.orEmpty()).let { if (it.isNotEmpty()) return it }
        return reachable(ownWrite)
    }

    /** [relays] without loopback, blanks and repeats, at most [MAX]. */
    fun reachable(relays: List<String>): List<String> {
        val seen = HashSet<String>()
        return relays.map(DMInbox::normalizedRelayURL)
            .filter { it.isNotEmpty() && !NostrService.isLoopbackRelay(it) && seen.add(it.lowercase()) }
            .take(MAX)
    }
}
