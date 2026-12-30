package com.nostrvault.service.feedback

import com.nostrvault.service.DMMessage
import com.nostrvault.service.DMService
import com.nostrvault.service.NostrService
import com.nostrvault.service.removeUnsent
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.onEach
import kotlinx.coroutines.launch

/**
 * Sends the feedback form as one ordinary private message ([DMService.sendDM])
 * from the account in use, and follows it until a relay takes it or none does.
 * Twin: FeedbackSender.swift.
 */
class FeedbackSender(
    private val messages: DMService,
    private val nostrService: NostrService,
    private val scope: CoroutineScope,
) {
    private val _progress = MutableStateFlow<FeedbackProgress>(FeedbackProgress.Idle)
    val progress: StateFlow<FeedbackProgress> = _progress.asStateFlow()

    private var job: Job? = null

    /** The not-sent bubble of the last try, and its account. The next one takes its place. */
    private var failed: Pair<String, String>? = null

    fun send(text: String) {
        if (_progress.value.isBusy) return
        val account = nostrService.activeHexPubkey
        if (account.isEmpty() || messages.loadedCacheKey != account) {
            _progress.value = FeedbackProgress.Failed(NOT_READY)
            return
        }
        _progress.value = FeedbackProgress.Signing
        job = scope.launch {
            val before = thread().map { it.id }.toSet()
            try {
                messages.sendDM(text, FeedbackForm.RECIPIENT, writtenAs = account)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                _progress.value = FeedbackProgress.Failed(e.message?.trim()?.ifEmpty { null } ?: "The message could not be sent.")
                return@launch
            }
            val id = thread().lastOrNull { it.isFromMe && it.content == text && it.id !in before }?.id
            if (!isStill(account) || id == null) {
                _progress.value = FeedbackProgress.Failed(SWITCHED_ACCOUNT)
                return@launch
            }
            failed?.let { (old, owner) -> if (owner == account) messages.removeUnsent(FeedbackForm.RECIPIENT, old) }
            failed = null
            messages._conversations
                .map { if (isStill(account)) FeedbackProgress.of(id, thread()) else FeedbackProgress.Failed(SWITCHED_ACCOUNT) }
                .onEach {
                    if (it is FeedbackProgress.Failed) failed = id to account
                    _progress.value = it
                }
                .first { !it.isBusy }
        }
    }

    /** The form was closed: the next one starts clean. A message already on its way still goes. */
    fun reset() {
        job?.cancel()
        failed = null
        _progress.value = FeedbackProgress.Idle
    }

    private fun isStill(account: String) = messages.loadedCacheKey == account && nostrService.activeHexPubkey == account

    private fun thread(): List<DMMessage> =
        messages._conversations.value.firstOrNull { it.id == FeedbackForm.RECIPIENT }?.messages.orEmpty()

    companion object {
        const val SWITCHED_ACCOUNT =
            "You switched account while this was sending. Open Messages on the account you sent it from to see if it went."
        const val NOT_READY = "Messages is still opening for this account. Try again in a moment."
    }
}
