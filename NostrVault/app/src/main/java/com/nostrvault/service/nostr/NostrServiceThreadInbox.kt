package com.nostrvault.service

import com.nostrvault.relay.DMInbox
import com.nostrvault.service.NostrService.Companion.isLoopbackRelay

/** Inbox relays asked per thread starter. Same cap as a send ([InboxTargets.RELAYS_PER_PERSON] on D-O1). */
internal const val THREAD_AUTHOR_INBOX_RELAYS = 3

/**
 * Outbox model, thread side (NIP-65): replies to [rootAuthor] are sent to
 * their inbox, the read relays in their kind 10002, which may be none of
 * this account's relays. Up to [THREAD_AUTHOR_INBOX_RELAYS] of them; none
 * while the list isn't known, and then it is asked for, so the next open
 * or refresh of the thread has it.
 */
internal fun NostrService.threadAuthorInbox(rootAuthor: String?): List<String> {
    if (rootAuthor.isNullOrBlank()) return emptyList()
    val list = _relayLists.value[rootAuthor]
    if (list == null) {
        fetchRelayLists(listOf(rootAuthor))
        return emptyList()
    }
    return list.asSequence()
        .map(DMInbox::normalizedRelayURL)
        .filter { it.isNotEmpty() && !it.contains("blastr") && !isLoopbackRelay(it) && isValidRelayUrl(it) }
        .distinctBy { it.lowercase() }
        .take(THREAD_AUTHOR_INBOX_RELAYS)
        .toList()
}
