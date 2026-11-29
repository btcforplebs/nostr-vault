package com.nostrvault.service

import android.util.Log
import com.nostrvault.service.NostrService.Companion.TAG
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Sends [event] to the inbox of every person it tags ([InboxTargets]). A
 * person whose relay list isn't known yet is looked up, and the send waits
 * up to [InboxTargets.UNKNOWN_LIST_WAIT_MS] for it, then goes without it.
 * Runs on its own, so the author's own relays ("Posted") never wait on it.
 */
internal fun NostrService.sendToInboxes(event: NostrEvent) {
    val people = InboxTargets.people(event.kind, event.tags, event.pubkey)
    if (people.isEmpty()) return
    scope.launch(Dispatchers.IO) {
        try {
            val unknown = InboxTargets.unknown(people, _relayLists.value)
            if (unknown.isNotEmpty()) {
                fetchRelayLists(unknown)
                withTimeoutOrNull(InboxTargets.UNKNOWN_LIST_WAIT_MS) {
                    _relayLists.first { known -> unknown.all { known.containsKey(it) } }
                }
            }
            InboxTargets.relays(people, _relayLists.value).forEach { fireAndForgetPublish(event, it) }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Log.w(TAG, "Inbox send failed: ${e.message}")
        }
    }
}

