package com.nostrvault.service

import com.nostrvault.relay.RelayLastSave.ListKind

/**
 * Settings > Relays' Save of a first relay list, after the user confirmed "No relay list found anywhere"
 * ([com.nostrvault.relay.RelayDraft.Plan.relayListConfirmable]). It goes out only while a lookup at Save still finds
 * no copy; a copy found by then is never overwritten ([publishOwnerRelayListTagsImpl]). Here rather than a member of
 * [NostrService] so the service file stays as it is (Logen "fix fully" 2026-12-16; iOS twin in RelayListSave).
 */
fun NostrService.publishFirstRelayList(tags: List<List<String>>, onDone: (String?) -> Unit = {}, account: String = ownerHexPubkey) =
    publishOwnerRelayListTagsImpl(tags, before = emptyList(), openedAt = null, onDone = onDone, confirmedNoList = true, account = account)

/** The same for a first DM inbox list ([com.nostrvault.relay.RelayDraft.Plan.dmListConfirmable], Logen 98fe1822). */
fun NostrService.publishFirstDMRelayList(dmRelays: List<String>, onDone: (String?) -> Unit = {}, account: String = ownerHexPubkey) =
    publishDMRelayList(dmRelays, before = emptyList(), openedAt = null, onDone = onDone, confirmedNoList = true, account = account)

/**
 * The owner's own kind 10002 / 10050 for Settings > Relays and its Save: up to 10 s, ended at once when a copy is
 * found and both settling indexers answered, else [com.nostrvault.relay.RelayDraft.FOUND_GRACE_MS] after the first
 * copy, the newest found winning (Logen 98fe1822: found on any relay = known, no wait for silent indexers).
 * A copy older than this phone's last Save ([com.nostrvault.relay.RelayLastSave]) doesn't end it.
 */
internal suspend fun NostrService.lookupOwnListImpl(kind: Int, owner: String, ask: List<String>): NostrService.ReplaceableLookup =
    lookupNewestReplaceableImpl(
        kind, owner, ask, com.nostrvault.relay.RelayDraft.LIST_LOOKUP_TIMEOUT_MS,
        endWhen = com.nostrvault.relay.RelayDraft::canEndEarly, graceAfterFoundMs = com.nostrvault.relay.RelayDraft.FOUND_GRACE_MS,
        notBefore = com.nostrvault.relay.RelayLastSave.shared.signedAt(owner, if (kind == 10050) ListKind.DMS else ListKind.RELAYS),
    )
