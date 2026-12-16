package com.nostrvault.service

/**
 * Settings > Relays' Save of a first relay list, after the user confirmed "No relay list found anywhere"
 * ([com.nostrvault.relay.RelayDraft.Plan.relayListConfirmable]). It goes out only while a lookup at Save still finds
 * no copy; a copy found by then is never overwritten ([publishOwnerRelayListTagsImpl]). Here rather than a member of
 * [NostrService] so the service file stays as it is (Logen "fix fully" 2026-12-16; iOS twin in RelayListSave).
 */
fun NostrService.publishFirstRelayList(tags: List<List<String>>, onDone: (String?) -> Unit = {}) =
    publishOwnerRelayListTagsImpl(tags, before = emptyList(), openedAt = null, onDone = onDone, confirmedNoList = true)
