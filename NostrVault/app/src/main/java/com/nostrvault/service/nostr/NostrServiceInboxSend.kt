package com.nostrvault.service

import android.util.Log
import com.nostrvault.service.NostrService.Companion.TAG
import com.nostrvault.ui.components.NostrMentions
import com.nostrvault.util.findAllOnce
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.withTimeoutOrNull
import java.util.concurrent.ConcurrentHashMap

/** People asked for an inbox list and found with none: pubkey -> time to ask again. */
private val noInboxUntil = ConcurrentHashMap<String, Long>()

/**
 * Inbox copies in flight at once. They share the 8 temp sockets with the
 * author's own fan-out and lookups; without this, up to 36 of them could
 * hold every slot (a dead relay for 10 s each).
 */
private val inboxSendGate = Semaphore(3)

/**
 * Sends [event] to the inbox of every person it tags ([InboxTargets]). A
 * person whose relay list isn't known yet is looked up, and the send waits
 * up to [InboxTargets.UNKNOWN_LIST_WAIT_MS] for it, then goes without it; a
 * person found with no inbox relays isn't asked again for
 * [InboxTargets.NO_INBOX_RETRY_MS]. Runs on its own, so the author's own
 * relays ("Posted") never wait on it.
 */
internal fun NostrService.sendToInboxes(event: NostrEvent) {
    if (event.kind !in InboxTargets.KINDS) return
    scope.launch(Dispatchers.IO) {
        try {
            val mentioned = NostrMentions.MENTION_REGEX.findAllOnce(event.content)
                .mapNotNull { NostrMentions.resolvePubkey(it.groupValues[1]) }
                .toList()
            val people = InboxTargets.people(event.kind, event.tags, event.pubkey, mentioned)
            if (people.isEmpty()) return@launch
            val unknown = InboxTargets.unknown(people, _relayLists.value, noInboxUntil, System.currentTimeMillis())
            if (unknown.isNotEmpty()) {
                fetchRelayLists(unknown)
                withTimeoutOrNull(InboxTargets.UNKNOWN_LIST_WAIT_MS) {
                    _relayLists.first { known -> unknown.all { known.containsKey(it) } }
                }
                val retryAt = System.currentTimeMillis() + InboxTargets.NO_INBOX_RETRY_MS
                unknown.filter { _relayLists.value[it] == null }.forEach { noInboxUntil[it] = retryAt }
            }
            InboxTargets.relays(people, _relayLists.value).forEach { fireAndForgetPublish(event, it, gate = inboxSendGate) }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Log.w(TAG, "Inbox send failed: ${e.message}")
        }
    }
}
