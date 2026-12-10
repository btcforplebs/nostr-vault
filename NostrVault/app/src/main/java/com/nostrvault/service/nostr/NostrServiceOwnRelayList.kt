package com.nostrvault.service

import kotlinx.coroutines.delay

/**
 * Looks [account]'s newest relay list (kind 10002) up now, on the relays Save reads relay lists from (the app's write
 * relays, a few read relays and the profile indexes, [relayListLookupRelays]), and takes a signed one into the caches
 * ([parseRelayListEvent]). Called when a follow finds no own write relays here, so a list that simply wasn't cached
 * yet no longer refuses the follow (Logen 2026-12-10, iOS #3451).
 */
internal suspend fun NostrService.refreshOwnRelayList(account: String): OwnRelayListRefresh {
    if (account.isBlank()) return OwnRelayListRefresh.None
    val lookup = runCatching { lookupNewestReplaceable(10002, account, relayListLookupRelays()) }
        .onFailure { if (it is kotlinx.coroutines.CancellationException) throw it }
        .getOrNull() ?: return OwnRelayListRefresh.Unknown
    // A copy dated too far ahead is not taken: a list exists, but it isn't known (lookup.ahead keeps confirmedNone off).
    val event = lookup.event?.takeIf { ListMerge.notAhead(it.createdAt) }
    val write = event?.let { ev ->
        parseRelayListEvent(account, ev.tags, ev.createdAt)
        profileRepository.parseRelayListTags(ev.tags).second
    }
    return OwnRelayListRefresh.outcome(write, confirmedNone = lookup.event == null && lookup.confirmedNone)
}

/**
 * The account's own write relays for a follow edit ([ownListRelays]). When that finds none, the relay list is looked
 * up again to tell "no list" from "no answer": a lookup nobody answered waits [OwnRelayListRefresh.RETRY_DELAYS_MS]
 * and asks again. Returns the relays and the last lookup's outcome (null when [ownListRelays] had them).
 */
internal suspend fun NostrService.ownRelaysForFollow(account: String): Pair<List<String>, OwnRelayListRefresh?> {
    if (account.isBlank()) return emptyList<String>() to OwnRelayListRefresh.None
    // The list this device holds, or one found by ownListRelays' own lookup.
    val known = ownListRelays(account)
    if (known.isNotEmpty()) return known to null
    var outcome = refreshOwnRelayList(account)
    for (wait in OwnRelayListRefresh.RETRY_DELAYS_MS) {
        if (outcome != OwnRelayListRefresh.Unknown) break
        delay(wait)
        outcome = refreshOwnRelayList(account)
    }
    return (if (outcome is OwnRelayListRefresh.Found) outcome.write else emptyList()) to outcome
}
