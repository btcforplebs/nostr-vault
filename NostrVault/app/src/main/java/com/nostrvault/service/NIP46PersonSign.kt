package com.nostrvault.service

import android.util.Log
import com.nostrvault.data.model.PostingAccount
import com.nostrvault.fips.FipsSignerLink
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.coroutines.cancellation.CancellationException

/**
 * The remote signs being retried ([SignerRetry]), for the pill and the
 * composer, plus Cancel and the nudge that asks again at once when the app
 * comes back to the front. iOS `NIP46Service+Retry`.
 */
object NIP46SignRetries {
    private const val TAG = "NIP46Service"
    private val retries = CopyOnWriteArrayList<SignerRetry>()
    private val _retrying = MutableStateFlow(false)
    /** True while any sign the person asked for is past its first try: "Still trying your signer…". */
    val retrying: StateFlow<Boolean> = _retrying.asStateFlow()

    /** Tries run here, not in the caller: a try past its deadline may still answer, and its answer may win. */
    internal val tryScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    internal fun begin(retry: SignerRetry) { retries.add(retry) }

    internal fun end(retry: SignerRetry) {
        retries.remove(retry)
        refresh()
    }

    internal fun refresh() {
        _retrying.value = retries.any { it.retrying.value && !it.cancelled }
    }

    /** Stop every sign being asked again; the screens that asked hear [NIP46SignError.Cancelled]. */
    fun cancelAll() {
        val now = retries.toList()
        now.forEach { it.cancel() }
        refresh()
        if (now.isNotEmpty()) Log.i(TAG, "NIP-46: you stopped waiting for your signer (${now.size} request(s))")
    }

    /**
     * The active account changed: every sign being waited on was asked by the account before it, so none is asked
     * again and no answer is taken. The callers hear [PostingAccount.AccountChangedException], not a Cancel.
     */
    fun accountSwitched() {
        val now = retries.toList()
        now.forEach { it.cancel(PostingAccount.AccountChangedException()) }
        refresh()
        if (now.isNotEmpty()) Log.i(TAG, "NIP-46: the account changed, stopped ${now.size} request(s) of the one before")
    }

    /** Coming back to the app is when a phone signer is most likely awake again: ask now. */
    fun nudgeAll() {
        retries.forEach { it.nudge() }
    }
}

/**
 * Signs [eventJson] for something the person did (a post, a reaction, a
 * follow, a DM seal) through the active bunker session. Each try gets
 * [SignerAnswerDeadline]'s time, counted from before [connect] (the log-in);
 * a try with no answer is asked again for up to [SignerRetryPlan.WINDOW_MS]
 * (5, 10, 20, 40, 60, 60… s apart), a refusal stops it at once, and the
 * first signed answer from any try is the one returned (meshign#33, Meshign
 * e5c1199a step 3). Throws a [NIP46SignError] saying why when none came.
 *
 * Every try goes to one signer: [signerKey] ([NIP46Service.signerKey] of the
 * account that asked), or the first session used when it isn't given. When the
 * account changes, the sign stops with [PostingAccount.AccountChangedException]
 * instead of asking another account's signer: [NIP46SignRetries.accountSwitched]
 * ends the wait, and [sameAccount] is asked before each send and before an
 * answer is accepted.
 */
suspend fun NIP46Service.signForPerson(
    eventJson: String,
    bunkerLink: String = "",
    signerKey: String = "",
    sameAccount: () -> Boolean = { true },
    connect: (suspend () -> Unit)? = null,
): String {
    val retry = SignerRetry()
    val tryMs = SignerAnswerDeadline.userActionMs(bunkerLink)
    var session: String? = signerKey.ifEmpty { activeSignerKey }
    NIP46SignRetries.begin(retry)
    try {
        val signed = SignerWait.shared.around {
            retry.run(
                scope = NIP46SignRetries.tryScope,
                tryDeadlineMs = tryMs,
                cancelledError = { NIP46SignError.Cancelled() },
                windowError = { NIP46SignError.NoAnswer((SignerRetryPlan.WINDOW_MS / 1000).toInt()) },
                isRetryable = NIP46SignError::meansNoAnswer,
                onRetrying = {
                    NIP46SignRetries.refresh()
                    Log.w("NIP46Service", "NIP-46: signer did not answer a request you made within ${tryMs / 1000} s, still trying")
                },
                onLateAnswer = {
                    Log.i("NIP46Service", "NIP-46: dropped a signer answer that came after the request was settled or cancelled")
                },
            ) { tryNumber, stillWanted ->
                if (!sameAccount()) throw PostingAccount.AccountChangedException()
                if (tryNumber > 1) Log.i("NIP46Service", "NIP-46: asking the signer again (try $tryNumber)")
                if (connect != null) {
                    try {
                        connect()
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        throw connectFailure(e.message)
                    }
                }
                // The log-in alone outlasted this try: a newer try (or Cancel) took over.
                if (!stillWanted()) throw NIP46SignError.NoAnswer(0)
                if (!sameAccount()) throw PostingAccount.AccountChangedException()
                val now = activeSignerKey
                synchronized(retry) {
                    if (session == null) session = now
                    // Dropped after an unanswered try ([NIP46Service.recheckSession]): the next one logs in again.
                    if (now == null && session != null) throw NIP46SignError.NotConnected()
                    if (now != session) throw PostingAccount.AccountChangedException()
                }
                signActiveOnce(eventJson, now)
            }
        }
        if (!sameAccount()) throw PostingAccount.AccountChangedException()
        return signed
    } finally {
        NIP46SignRetries.end(retry)
    }
}

/** A log-in that failed: a signer for another account or a link this build refuses is an answer; anything else is "not reached". */
internal fun connectFailure(message: String?): NIP46SignError {
    val why = message.orEmpty()
    return if (why.startsWith("This bunker signs as") || why == FipsSignerLink.NEEDS_NEWER_BUILD || why.startsWith("No bunker configured")) {
        NIP46SignError.SignerFailed(why)
    } else {
        NIP46SignError.NotConnected(why.ifEmpty { null })
    }
}
