package com.nostrvault.service

import android.content.Context
import android.content.SharedPreferences
import android.util.Log
import com.nostrvault.ui.notification.NotificationManager
import com.nostrvault.util.WalletTransaction
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import javax.inject.Inject
import javax.inject.Singleton

/**
 * The Wallet page's payments. They run here, not in the page, so leaving it neither stops one nor
 * loses its result: the result is always a pill, whatever page is up. A payment the wallet never
 * confirmed is remembered ([unclear], saved, so it outlives the app being closed while a wallet app
 * is open), and the page warns before another goes out. Main thread.
 */
@Singleton
class WalletPayments internal constructor(
    private val nwcService: NWCService,
    private val notifications: NotificationManager,
    private val prefs: SharedPreferences,
    private val scope: CoroutineScope,
    private val now: () -> Long = { System.currentTimeMillis() },
) {
    @Inject constructor(
        @ApplicationContext context: Context,
        nwcService: NWCService,
        notifications: NotificationManager,
    ) : this(
        nwcService, notifications, context.getSharedPreferences("wallet_payments", Context.MODE_PRIVATE),
        CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate),
    )

    /** A payment the wallet was asked for and hasn't proved either way. [what]: "21 sats to bob@example.com". */
    @Serializable
    data class Unclear(val what: String, val atMs: Long, val paymentHash: String? = null)

    sealed interface Outcome {
        data object Paid : Outcome
        /** No money moved: it can be tried again. */
        data class NotPaid(val why: String) : Outcome
        /** The wallet may still pay it. */
        data object MayStillPay : Outcome
    }

    /** Thrown by a payment's invoice step to say, in its own words, that nothing was sent. */
    class NothingSent(message: String) : Exception(message)

    private val _paying = MutableStateFlow(false)
    /** A payment is on its way, started from this page or an earlier visit to it. */
    val paying: StateFlow<Boolean> = _paying.asStateFlow()

    private val _unclear = MutableStateFlow(load())
    /** The last payment that never got a clear answer; another needs the warning first. */
    val unclear: StateFlow<Unclear?> = _unclear.asStateFlow()

    /**
     * Pays the invoice [invoice] fetches. Null when nothing was started: one is still on its way, or
     * the last is [unclear] and the person hasn't been [warned] about it.
     */
    fun pay(what: String, sent: String, warned: Boolean, invoice: suspend () -> String): Deferred<Outcome>? {
        if (_paying.value) return null
        val before = current()
        if (before != null && !warned) {
            notifications.showError(warning(before))
            return null
        }
        _paying.value = true
        return scope.async {
            val outcome = try {
                run(what, before, invoice)
            } finally {
                _paying.value = false
            }
            when (outcome) {
                Outcome.Paid -> notifications.showToast(sent)
                is Outcome.NotPaid -> notifications.showError(outcome.why)
                Outcome.MayStillPay -> notifications.showError(MAY_STILL_PAY)
            }
            outcome
        }
    }

    private suspend fun run(what: String, before: Unclear?, invoice: suspend () -> String): Outcome {
        val bolt11 = try {
            invoice()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            return Outcome.NotPaid(e.message ?: FAILED)
        }
        // Saved before the wallet is asked: the app can be closed while it answers.
        save(Unclear(what, now(), com.nostrvault.util.Bolt11.paymentHash(bolt11)))
        return try {
            nwcService.payInvoice(bolt11)
            save(null)
            Outcome.Paid
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Log.w(TAG, "Payment: ${e.message}")
            if (NWCService.mayStillSettle(e)) return Outcome.MayStillPay
            // This one never paid; an earlier unclear one still might.
            save(before)
            Outcome.NotPaid(e.message ?: FAILED)
        }
    }

    /** The wallet's history shows how the unclear payment ended: no more warning. */
    fun seenInHistory(page: List<WalletTransaction>) {
        val hash = _unclear.value?.paymentHash ?: return
        if (_paying.value) return
        if (page.any { it.paymentHash.equals(hash, ignoreCase = true) && it.state in ENDED }) save(null)
    }

    /** [unclear], unless it is too old to still go through. */
    private fun current(): Unclear? = _unclear.value?.takeIf { now() - it.atMs <= KEEP_MS }

    private fun load(): Unclear? = prefs.getString(KEY, null)
        ?.let { runCatching { Json.decodeFromString(Unclear.serializer(), it) }.getOrNull() }
        ?.takeIf { now() - it.atMs <= KEEP_MS }

    private fun save(next: Unclear?) {
        _unclear.value = next
        prefs.edit().putString(KEY, next?.let { Json.encodeToString(Unclear.serializer(), it) }).commit()
    }

    companion object {
        private const val TAG = "WalletPayments"
        private const val KEY = "unclear"
        private const val FAILED = "Payment failed"
        /** How long an unconfirmed payment is warned about. */
        internal const val KEEP_MS = 24 * 60 * 60 * 1000L
        private val ENDED = setOf(WalletTransaction.State.SETTLED, WalletTransaction.State.FAILED)

        const val MAY_STILL_PAY = "Your wallet didn't confirm the payment. It may still go " +
            "through, so check History before sending again."

        fun warning(last: Unclear): String =
            "Your last payment (${last.what}) was never confirmed and may still go through. " +
                "Check History first, or you could pay twice."
    }
}
