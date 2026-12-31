package com.nostrvault.service

import com.nostrvault.fips.FipsUrl
import com.nostrvault.relay.DMInbox
import com.nostrvault.util.LocalHost
import com.nostrvault.util.UrlSafety
import java.net.URI

/**
 * Where a private message (NIP-17 gift wrap, or a NIP-04 kind 4) is sent:
 * the recipient's message inbox (kind 10050); if they published none, the
 * inbox in their relay list (10002 read); failing both, your own write
 * relays. At most [MAX] relays, the same on every platform (iOS
 * DMSendRelays.swift, web net/dms.js). Someone else's lists count only their
 * public relays ([theirs]); your own keep your home relays ([reachable]).
 */
object DMSendRelays {
    /** Message inbox relays per send. */
    const val MAX = 3

    /** [own]: the lists are one of this device's accounts', not someone else's. */
    fun pick(dmInbox: List<String>?, inbox: List<String>?, ownWrite: List<String>, own: Boolean = false): List<String> {
        listed(dmInbox, own).let { if (it.isNotEmpty()) return it }
        listed(inbox, own).let { if (it.isNotEmpty()) return it }
        return reachable(ownWrite)
    }

    /** What a person's list gives to send to: all [reachable] for your [own] account, else [theirs]. */
    fun listed(relays: List<String>?, own: Boolean): List<String> =
        if (own) reachable(relays.orEmpty()) else theirs(relays.orEmpty())

    /** As [listed], without the relays already [tried] for this message. */
    fun untried(relays: List<String>, own: Boolean, tried: List<String>): List<String> {
        val done = tried.mapTo(HashSet()) { DMInbox.normalizedRelayURL(it).lowercase() }
        return listed(relays.filterNot { DMInbox.normalizedRelayURL(it).lowercase() in done }, own)
    }

    /** Someone else's [relays]: the public ones, then as [reachable]. */
    fun theirs(relays: List<String>): List<String> = reachable(relays.filter(::isPublic))

    /** A `wss://` relay on the public internet: not this device, a home network or the mesh. */
    private fun isPublic(relay: String): Boolean {
        val url = relay.trim()
        if (!InboxTargets.isPublicRelay(url)) return false
        val uri = URI(url)
        val host = LocalHost.normalize(uri.host ?: uri.rawAuthority.substringBefore(':'))
        if (FipsUrl.isFipsHost(host) || host.endsWith(".lan") || host.endsWith(".home.arpa")) return false
        // An IPv6 address is checked as it stands; nothing is looked up.
        return !host.contains(':') || !UrlSafety.isBlockedHost(host)
    }

    /** [relays] without loopback, blanks and repeats, at most [MAX]. */
    fun reachable(relays: List<String>): List<String> {
        val seen = HashSet<String>()
        return relays.map(DMInbox::normalizedRelayURL)
            .filter { it.isNotEmpty() && !NostrService.isLoopbackRelay(it) && seen.add(it.lowercase()) }
            .take(MAX)
    }
}
