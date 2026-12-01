package com.nostrvault.data.podcast

import com.nostrvault.relay.HavenBridge
import com.nostrvault.util.findAllOnce

/**
 * Finds an npub a podcast feed names for its podcaster. No standard settles
 * this yet (design §2), so read these in order and stop at the first hit:
 * 1. `<podcast:socialInteract protocol="nostr" accountId|uri=…>` on the channel
 * 2. a `<podcast:person href>` that is a `nostr:npub…` or `njump.me/npub…` link
 * 3. an `npub1…` in `<itunes:owner>` or the channel description
 *
 * Anyone can put any npub in their own feed, so the result is a claim the
 * feed makes ("linked by the feed"), never a verified link.
 * Apple twin: PodcastNostrLink.swift.
 */
object PodcastNostrLink {
    /** "npub1" plus 58 bech32 characters (32-byte key + checksum). */
    private val pattern = Regex("npub1[02-9ac-hj-np-z]{58}", RegexOption.IGNORE_CASE)

    fun npub(
        socialInteract: List<String>,
        personHrefs: List<String>,
        ownerText: String,
        description: String?,
    ): String? {
        for (s in socialInteract) first(s)?.let { return it }
        for (h in personHrefs) {
            val l = h.lowercase()
            if (!l.startsWith("nostr:") && !l.contains("njump.me/")) continue
            first(h)?.let { return it }
        }
        first(ownerText)?.let { return it }
        description?.let { d -> first(d)?.let { return it } }
        return null
    }

    /** The first well-formed npub in [text], lowercased, checksum checked. */
    fun first(text: String): String? =
        pattern.findAllOnce(text)
            .map { it.value.lowercase() }
            .firstOrNull { HavenBridge.decodeNpub(it) != null }
}
