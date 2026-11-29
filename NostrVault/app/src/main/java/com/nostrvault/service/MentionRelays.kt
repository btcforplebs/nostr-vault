package com.nostrvault.service

import com.nostrvault.relay.HavenConfig

/**
 * Outbox model, mentions side (NIP-65): people send replies and tags to the
 * read relays in your kind 10002 (your inbox), so that is where the feed asks
 * for `#p` mentions. Not your write relays (My posts) and not a follow's own
 * relay: nobody is told to send your mentions there. The Apple twin is
 * `FeedService+FeedSubscription.swift` (A-O3).
 */
object MentionRelays {

    /** Keys of the relays mentions are asked from: this phone's relay and inbox, and your inbox relays. */
    fun keys(config: HavenConfig): Set<String> = keys(
        local = listOfNotNull(config.nostrURL, config.localInboxURL),
        inbox = config.inboxRelays.orEmpty() + config.readRelays,
    )

    fun keys(local: List<String>, inbox: List<String>): Set<String> =
        (local + inbox).map(::key).filter { it.isNotEmpty() }.toSet()

    /** Whether [relayUrl] is asked for mentions, given [keys]. */
    fun asks(relayUrl: String, keys: Set<String>): Boolean = key(relayUrl) in keys

    private fun key(url: String) = url.trim().trimEnd('/').lowercase()
}
