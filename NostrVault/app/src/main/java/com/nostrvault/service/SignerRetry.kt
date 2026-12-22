package com.nostrvault.service

import com.nostrvault.fips.FipsSignerLink
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import kotlin.coroutines.cancellation.CancellationException

/**
 * How long someone waits on a remote signer for a thing they did (a post, a
 * reaction, a follow) before the app treats that try as unanswered.
 *
 * The Go bridge gives each step its own timeout (log-in up to 60 s, then
 * `sign_event` 90 s), so a signer that never answered kept a post on
 * "Waiting for your signer…" for minutes (meshign#33). Each try now gets
 * [USER_ACTION_MS], counted from before the log-in. The Go call is not cut
 * short: it ends on its own timeout and a late answer is dropped, or wins if
 * nothing has answered yet ([SignerRetry]). iOS `SignerAnswerDeadline`.
 */
object SignerAnswerDeadline {
    const val USER_ACTION_MS = 30_000L
    /** A FIPS signer may be a locked phone that must be woken first (~40 s measured for Meshign). */
    const val FIPS_USER_ACTION_MS = 60_000L

    fun userActionMs(bunkerLink: String): Long =
        if (FipsSignerLink.namesFips(bunkerLink)) FIPS_USER_ACTION_MS else USER_ACTION_MS
}

/**
 * When a sign the person asked for gets no answer, keep asking for a few
 * minutes instead of failing at the first deadline (Meshign e5c1199a step 3):
 * a phone signer that is asleep sees a request only once it wakes. iOS
 * `SignerRetryPlan`.
 */
object SignerRetryPlan {
    /** How long to keep trying, from the first request. */
    const val WINDOW_MS = 300_000L
    /** The wait before each new try, by tries made so far; the last repeats. */
    val BACKOFF_MS = listOf(5_000L, 10_000L, 20_000L, 40_000L, 60_000L)
    /** At most this many tries may still be waiting on the signer at once. */
    const val MAX_TRIES_IN_FLIGHT = 2

    fun delayAfterTry(tries: Int): Long =
        if (tries <= 0) 0L else BACKOFF_MS[minOf(tries, BACKOFF_MS.size) - 1]

    /** Another try must have at least a second before the window ends. */
    fun mayTryAgain(elapsedMs: Long, windowMs: Long = WINDOW_MS): Boolean = elapsedMs + 1_000 < windowMs
}

/**
 * One sign the person asked for, being retried. Every try signs the same
 * event; the first signed answer from any try wins, even a late one from an
 * earlier try, and every other answer (or any answer after [cancel]) is
 * dropped, so one event is never handed out twice. iOS `SignerRetry`.
 *
 * [clock] is milliseconds on the same timeline as `delay` (tests pass the
 * test scheduler's time).
 */
class SignerRetry(private val clock: () -> Long = System::currentTimeMillis) {
    private val lock = Any()
    private val _retrying = MutableStateFlow(false)
    /** True once the first try got no answer: the person is told it is still trying. */
    val retrying: StateFlow<Boolean> = _retrying.asStateFlow()

    @Volatile var tries = 0
        private set
    @Volatile var cancelled = false
        private set
    @Volatile private var nudged = false
    @Volatile private var cancelReason: Throwable? = null
    @Volatile private var onCancel: (() -> Unit)? = null
    @Volatile private var wake: (() -> Unit)? = null

    /** Stop trying. Whatever the signer answers from now on is dropped. The caller hears [reason], or that the person cancelled. */
    fun cancel(reason: Throwable? = null) {
        if (cancelled) return
        cancelReason = reason
        cancelled = true
        onCancel?.invoke()
        onCancel = null
    }

    /** Try now instead of waiting out the backoff (the app came back to the front). */
    fun nudge() {
        nudged = true
        wake?.invoke()
    }

    /**
     * Runs [attempt] until one try answers, the signer refuses, the window
     * ends or the person cancels. Tries run in [scope] so a try outlives its
     * deadline (its answer may still win); the loop itself runs in the caller.
     *
     * - [isRetryable]: errors that mean "no answer"; any other error from any
     *   try (a refusal) ends it at once.
     * - [attempt] gets the try number and `stillWanted`: check it right before
     *   sending, it is false once a newer try, an answer or Cancel took over.
     */
    @OptIn(ExperimentalCoroutinesApi::class)
    suspend fun <T> run(
        scope: CoroutineScope,
        tryDeadlineMs: Long,
        windowMs: Long = SignerRetryPlan.WINDOW_MS,
        delayAfterTry: (Int) -> Long = SignerRetryPlan::delayAfterTry,
        cancelledError: () -> Throwable,
        windowError: (Throwable?) -> Throwable,
        isRetryable: (Throwable) -> Boolean,
        onRetrying: () -> Unit = {},
        onLateAnswer: () -> Unit = {},
        attempt: suspend (tryNumber: Int, stillWanted: () -> Boolean) -> T,
    ): T {
        val outcome = CompletableDeferred<Result<T>>()
        val poke = Channel<Unit>(Channel.CONFLATED)
        var current = 0
        var currentFailure: Throwable? = null
        var inFlight = 0
        fun settle(result: Result<T>): Boolean = outcome.complete(result).also { poke.trySend(Unit) }
        suspend fun pauseUntil(at: Long) {
            val wait = at - clock()
            if (wait > 0) withTimeoutOrNull(wait) { poke.receive() }
        }

        wake = { poke.trySend(Unit) }
        onCancel = { settle(Result.failure(cancelReason ?: cancelledError())) }
        if (cancelled) settle(Result.failure(cancelReason ?: cancelledError()))
        val started = clock()
        var lastError: Throwable? = null
        try {
            while (!outcome.isCompleted) {
                val number = synchronized(lock) {
                    tries += 1
                    nudged = false
                    current = tries
                    currentFailure = null
                    inFlight += 1
                    tries
                }
                scope.launch {
                    val result = try {
                        Result.success(attempt(number) { !outcome.isCompleted && synchronized(lock) { current == number } })
                    } catch (e: CancellationException) {
                        Result.failure(cancelledError())
                    } catch (e: Throwable) {
                        Result.failure(e)
                    }
                    synchronized(lock) { inFlight -= 1 }
                    result.fold(
                        // The first answer from any try, even one past its deadline.
                        onSuccess = { if (!settle(result)) onLateAnswer() },
                        onFailure = { error ->
                            // A refusal from any try is the person's answer: stop at once.
                            // A "no answer" only counts for the newest try.
                            if (!isRetryable(error)) settle(result)
                            else synchronized(lock) { if (current == number) currentFailure = error }
                        },
                    )
                    poke.trySend(Unit)
                }

                // This try's answer, failure or deadline.
                val tryEnd = clock() + tryDeadlineMs
                while (!outcome.isCompleted && synchronized(lock) { currentFailure } == null && clock() < tryEnd) pauseUntil(tryEnd)
                if (outcome.isCompleted) break
                synchronized(lock) { currentFailure }?.let { lastError = it }

                if (!_retrying.value) {
                    _retrying.value = true
                    onRetrying()
                }
                val elapsed = clock() - started
                val resumeAt = clock() + minOf(delayAfterTry(number), maxOf(0L, windowMs - elapsed))
                while (!outcome.isCompleted && !nudged && clock() < resumeAt) pauseUntil(resumeAt)
                if (outcome.isCompleted) break
                if (!SignerRetryPlan.mayTryAgain(clock() - started, windowMs)) {
                    settle(Result.failure(windowError(lastError)))
                    break
                }
                // Never more than MAX_TRIES_IN_FLIGHT requests waiting on the signer.
                val limit = started + windowMs
                while (!outcome.isCompleted && synchronized(lock) { inFlight } >= SignerRetryPlan.MAX_TRIES_IN_FLIGHT) {
                    if (clock() >= limit) {
                        settle(Result.failure(windowError(lastError)))
                        break
                    }
                    pauseUntil(limit)
                }
            }
        } finally {
            // The caller went away: nothing it would see may be sent or kept.
            if (!outcome.isCompleted) settle(Result.failure(cancelledError()))
            wake = null
            onCancel = null
        }
        return outcome.getCompleted().getOrThrow()
    }
}
