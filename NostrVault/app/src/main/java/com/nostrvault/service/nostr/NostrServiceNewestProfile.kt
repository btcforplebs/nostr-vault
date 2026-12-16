package com.nostrvault.service

import com.nostrvault.data.model.FeedProfile

/**
 * Asks the account's own relays and the profile indexers for [pubkey]'s newest
 * kind 0 and shows it when it is newer than the profile held. Edit Profile and
 * the Wallet's lightning address open from [NostrService.profiles], which can
 * hold an older copy one relay still serves. Returns the profile held after.
 * Apple twin: `NostrService.refreshNewestProfile`.
 */
suspend fun NostrService.refreshNewestProfile(
    pubkey: String,
    /** Where to ask; null = the account's own relays and the indexers. */
    relays: List<String>? = null,
    timeoutMs: Long = 6_000,
): FeedProfile? {
    if (pubkey.isEmpty()) return null
    val ask = relays ?: ProfileIndexers.lookupRelays(outboxRelays.value[pubkey].orEmpty() + relayLists.value[pubkey].orEmpty())
    val event = lookupNewestReplaceable(0, pubkey, ask, timeoutMs).event ?: return profiles.value[pubkey]
    val held = profiles.value[pubkey]
    if (event.pubkey == pubkey && ProfileIndexers.isNewer(event.createdAt, held?.createdAt)) {
        val (parsed, _) = profileRepository.parseMetadataContent(event.content, pubkey, held) ?: return held
        showLocalProfile(pubkey, parsed.copy(createdAt = event.createdAt, fetchedAt = System.currentTimeMillis()))
    }
    return profiles.value[pubkey]
}
