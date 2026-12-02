package com.nostrvault.service

import com.nostrvault.data.model.*
import com.nostrvault.data.remote.WebSocketClient
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.serialization.json.*
import com.nostrvault.service.FeedService.Companion.MAX_INJECTED_IDS

    /** Take a like back locally only (a reaction that was never signed). */
    fun FeedService.unlikeNote(noteId: String) {
        _likedEventIds.value = _likedEventIds.value - noteId
        _myReactions.value = _myReactions.value - noteId
        bumpReactionCount(noteId, -1)
        saveInteractionState()
    }

    /** Zap a note (placeholder — full zap flow requires LNURL). */
    fun FeedService.zapNote(noteId: String, amount: Long) {
        val existing = _zappedEventIds.value.toMutableMap()
        existing[noteId] = (existing[noteId] ?: 0) + amount.toInt()
        _zappedEventIds.value = existing

        val stats = _noteStats.value.toMutableMap()
        val existing2 = stats[noteId] ?: NoteStats()
        stats[noteId] = existing2.copy(
            zapCount = existing2.zapCount + 1,
            zapAmountSats = existing2.zapAmountSats + amount,
        )
        _noteStats.value = stats
    }

    fun FeedService.injectExternalEvent(eventJson: String, eventId: String) {
        if (!injectedEventIds.add(eventId)) return
        if (injectedEventIds.size > MAX_INJECTED_IDS) {
            injectedEventIds.clear()
        }

        val config = configStore.config.value
        val inboxUrl = config.localInboxURL ?: return

        scope.launch(Dispatchers.IO) {
            val client = WebSocketClient(url = inboxUrl, scope = scope, trustLocalhost = true, autoReconnect = false)
            // Done is the relay's accepted OK, not the send: the Vault's store
            // read then finds the note (InjectionNotifyGate, Apple #2932).
            val stored = try {
                withTimeoutOrNull(INJECTION_OK_TIMEOUT_MS) {
                    // Listen before connecting; the flow does not replay.
                    val answer = async(start = CoroutineStart.UNDISPATCHED) {
                        client.messages.first { InjectionNotifyGate.answers(it, eventId) }
                    }
                    client.connect()
                    client.connectionState.first { it == WebSocketClient.ConnectionState.CONNECTED }
                    client.send("[\"EVENT\",$eventJson]")
                    InjectionNotifyGate.isAcceptedOK(answer.await())
                } ?: false
            } finally {
                client.disconnect()
            }
            if (stored) InjectionNotifyGate.answered(scope)
        }
    }

    private const val INJECTION_OK_TIMEOUT_MS = 5_000L
