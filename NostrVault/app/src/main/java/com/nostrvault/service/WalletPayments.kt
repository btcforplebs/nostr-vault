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
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.Json
import javax.inject.Inject
import javax.inject.Singleton

/**
 * The Wallet page's payments. They run here, not in the page, so leaving it neither stops one nor
 * loses its result: the result is always a pill, whatever page is up. Every payment the wallet never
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
    /** The payments that never got a clear answer, oldest first. Ask [current] before warning: these can be too old. */
    val unclear: StateFlow<List<Unclear>> = _unclear.asStateFlow()

    /**
     * Pays the invoice [invoice] fetches. Null when nothing was started: one is still on its way, or
     * some are [unclear] and the person hasn't been [warned] about it.
     */
    fun pay(what: String, sent: String, warned: Boolean, invoice: suspend () -> String): Deferred<Outcome>? {
        if (_paying.value) return null
        val open = current()
        if (open.isNotEmpty() && !warned) {
            notifications.showError(warning(open))
            return null
        }
        _paying.value = true
        return scope.async {
            val outcome = try {
                run(what, invoice)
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

    private suspend fun run(what: String, invoice: suspend () -> String): Outcome {
        val bolt11 = try {
            invoice()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            return Outcome.NotPaid(e.message ?: FAILED)
        }
        // Saved before the wallet is asked: the app can be closed while it answers.
        val mine = Unclear(what, now(), com.nostrvault.util.Bolt11.paymentHash(bolt11))
        save(current() + mine)
        return try {
            nwcService.payInvoice(bolt11)
            // An invoice is paid once, so this also settles an earlier try at the same one.
            save((_unclear.value - mine).filterNot { it.isFor(mine.paymentHash) })
            Outcome.Paid
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Log.w(TAG, "Payment: ${e.message}")
            if (NWCService.mayStillSettle(e)) return Outcome.MayStillPay
            // This one never paid; the earlier unclear ones still might.
            save(_unclear.value - mine)
            Outcome.NotPaid(e.message ?: FAILED)
        }
    }

    /** The wallet's history shows how some unclear payments ended: no more warning about those. */
    fun seenInHistory(page: List<WalletTransaction>) {
        if (_paying.value) return
        val ended = page.filter { it.state in ENDED }
        val left = _unclear.value.filterNot { u -> ended.any { u.isFor(it.paymentHash) } }
        if (left.size != _unclear.value.size) save(left)
    }

    /** [unclear] without those too old to still go through. */
    fun current(): List<Unclear> = _unclear.value.recent()

    private fun List<Unclear>.recent() = filter { now() - it.atMs <= KEEP_MS }

    private fun Unclear.isFor(hash: String?) = hash != null && hash.equals(paymentHash, ignoreCase = true)

    private fun load(): List<Unclear> = prefs.getString(KEY, null)
        ?.let { runCatching { Json.decodeFromString(LIST, it) }.getOrNull() }
        .orEmpty().recent()

    private fun save(next: List<Unclear>) {
        _unclear.value = next
        prefs.edit().putString(KEY, if (next.isEmpty()) null else Json.encodeToString(LIST, next)).commit()
    }

    companion object {
        private const val TAG = "WalletPayments"
        private const val KEY = "unclear"
        private val LIST = ListSerializer(Unclear.serializer())
        private const val FAILED = "Payment failed"
        /** How long an unconfirmed payment is warned about. */
        internal const val KEEP_MS = 24 * 60 * 60 * 1000L
        private val ENDED = setOf(WalletTransaction.State.SETTLED, WalletTransaction.State.FAILED)

        const val MAY_STILL_PAY = "Your wallet didn't confirm the payment. It may still go " +
            "through, so check History before sending again."

        /** Names every payment in [open], which isn't empty. */
        fun warning(open: List<Unclear>): String {
            val which = open.singleOrNull()?.let { "An earlier payment (${it.what}) was" }
                ?: "${open.size} earlier payments (${open.joinToString("; ") { it.what }}) were"
            return "$which never confirmed and may still go through. " +
                "Check History first, or you could pay twice."
        }
    }
}
