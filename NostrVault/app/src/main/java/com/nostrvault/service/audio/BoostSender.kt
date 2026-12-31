package com.nostrvault.service.audio

import android.content.Context as AndroidContext
import android.content.SharedPreferences
import com.nostrvault.data.audio.AudioZapItem
import com.nostrvault.data.audio.BoostPlan
import com.nostrvault.data.audio.ZapRequestTags
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.PostingAccount
import com.nostrvault.service.EventPublisher
import com.nostrvault.service.LNURLService
import com.nostrvault.service.NWCNoPreimageException
import com.nostrvault.service.NWCNotSentException
import com.nostrvault.service.NWCTimeoutException
import com.nostrvault.service.NWCWalletChangedException
import com.nostrvault.service.NWCWalletException
import com.nostrvault.service.NostrService
import com.nostrvault.service.PayingWallet
import com.nostrvault.service.PendingZaps
import com.nostrvault.service.SentZapLog
import com.nostrvault.service.WalletPayments
import com.nostrvault.service.WalletStatus
import com.nostrvault.service.NWCService
import com.nostrvault.ui.notification.NotificationManager
import com.nostrvault.util.RelayGiven
import com.nostrvault.util.ZapComment
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.Json
import javax.inject.Inject
import javax.inject.Singleton

/**
 * Sends a boost (F4 design §4e), one payment per recipient from [BoostPlan.payments]. Each is a zap (signed 9734
 * naming the episode or song) when the recipient's LNURL takes zaps and we know their key, else an LNURL-pay with the
 * `"Boost @mm:ss · …"` comment. The invoice is checked for the exact amount and paid by the linked NWC wallet
 * ([WalletStatus]). With no wallet, nothing is sent and no network call is made. One recipient failing never stops the others.
 * The account at the tap signs every zap, or that zap isn't sent. A switch doesn't stop payments that carry no
 * signature: the phone has one wallet, whichever account is active. The wallet linked at the tap pays every part: once it
 * is disconnected or switched, the parts not sent yet aren't sent ([PayingWallet]).
 *
 * A boost runs here, not in its sheet, so closing the sheet neither cuts it short nor loses its result (always a pill).
 * It is pending from the tap ([PendingZaps]), and stays so after an unclear answer, also when the app was closed: another
 * one for the same song asks first. Main thread.
 * Apple twin `Services/Audio/BoostSender.swift`.
 */
@Singleton
class BoostSender internal constructor(
    private val nostrService: NostrService,
    private val configStore: ConfigStore,
    private val nwcService: NWCService,
    private val walletStatus: WalletStatus,
    private val notifications: NotificationManager,
    private val prefs: SharedPreferences,
    private val scope: CoroutineScope,
    private val sentZaps: SentZapLog? = null,
    private val now: () -> Long = { System.currentTimeMillis() },
) {
    @Inject constructor(
        @ApplicationContext context: AndroidContext,
        nostrService: NostrService,
        configStore: ConfigStore,
        nwcService: NWCService,
        walletStatus: WalletStatus,
        notifications: NotificationManager,
        sentZaps: SentZapLog,
    ) : this(
        nostrService, configStore, nwcService, walletStatus, notifications,
        context.getSharedPreferences("nv_boosts", AndroidContext.MODE_PRIVATE),
        CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate), sentZaps,
    )

    /** A boost the wallet may still pay: what it is for, and when it was sent. */
    @Serializable
    private data class Open(val key: String, val atMs: Long)

    private val pending = PendingZaps(now)
    private var open: List<Open> = load()

    init {
        // Sent before the app was closed. Never [PendingZaps.Claim.answered], so they ask until it is closed again.
        open.forEach { pending.claim(it.key) }
    }

    sealed interface Result {
        data object Paid : Result

        /** The wallet didn't answer: it may still pay. Never sent again here. */
        data object MayStillSettle : Result
        data class Failed(val why: String) : Result
    }

    data class Context(
        val episode: String,
        val seconds: Double,
        val message: String,
        val item: AudioZapItem,
        /** The account active when Send was tapped. */
        val account: PostingAccount.Lock,
    )

    /**
     * Sends a boost for [key] (the song or episode). Null when an earlier one for it may still be on its way: say so,
     * and the same tap again within [PendingZaps.CONFIRM_MS] sends it.
     */
    fun start(key: String, payments: List<BoostPlan.Payment>, context: Context): Deferred<Map<String, Result>>? {
        val claim = pending.claim(key) ?: return null
        // Saved before any wallet is asked: the app can be closed while it answers.
        val mine = Open(key, now())
        save(open + mine)
        val wallet = PayingWallet.of(configStore.config.value)
        return scope.async {
            val results = send(payments, context, wallet)
            if (Result.MayStillSettle !in results.values) {
                claim.end()
                save(open - mine)
            }
            report(payments, results)
            results
        }
    }

    private fun report(payments: List<BoostPlan.Payment>, results: Map<String, Result>) {
        val why = results.values.filterIsInstance<Result.Failed>().firstOrNull()?.why
        when {
            Result.MayStillSettle in results.values -> notifications.showError(MAY_STILL_PAY)
            why == null -> notifications.showToast("Boost sent: ${BoostPlan.total(payments)} sats")
            Result.Paid in results.values -> notifications.showError("Part of your boost wasn't sent: $why")
            else -> notifications.showError("Your boost wasn't sent: $why")
        }
    }

    private fun load(): List<Open> = prefs.getString(OPEN_KEY, null)
        ?.let { runCatching { Json.decodeFromString(OPEN_LIST, it) }.getOrNull() }
        .orEmpty().filter { now() - it.atMs <= WalletPayments.KEEP_MS }

    private fun save(next: List<Open>) {
        open = next
        prefs.edit().putString(OPEN_KEY, if (next.isEmpty()) null else Json.encodeToString(OPEN_LIST, next)).commit()
    }

    internal suspend fun send(
        payments: List<BoostPlan.Payment>,
        context: Context,
        wallet: PayingWallet = PayingWallet.of(configStore.config.value),
    ): Map<String, Result> {
        val out = LinkedHashMap<String, Result>()
        var walletGone = false
        for (p in payments) {
            // Nothing more goes out after that, even when the first wallet is linked again.
            walletGone = walletGone || !wallet.holds(configStore.config.value)
            if (walletGone) {
                out[p.recipient.address] = Result.Failed(WALLET_CHANGED)
                continue
            }
            var asked = false
            out[p.recipient.address] = try {
                send(p, context, wallet) { asked = true }
            } catch (e: Exception) {
                // A signer's wait is cancelled when Android closes our screen behind it. That, or anything unexpected,
                // ends this one payment, not the boost, unless the boost itself was cancelled.
                currentCoroutineContext().ensureActive()
                if (asked) Result.MayStillSettle else Result.Failed(STOPPED)
            }
            if (out[p.recipient.address] == Result.Failed(WALLET_CHANGED)) walletGone = true
        }
        return out
    }

    /** [asking] is called right before the wallet is asked: from then on it may pay, whatever goes wrong here. */
    private suspend fun send(p: BoostPlan.Payment, context: Context, wallet: PayingWallet, asking: () -> Unit): Result {
        val msat = p.sats * 1000
        // No wallet: refuse before any lookup, as ZapSendService does.
        if (!walletStatus.current().hasWallet) return Result.Failed(NO_WALLET)
        val pay = try {
            LNURLService.resolveAddress(p.recipient.address)
        } catch (e: Exception) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            return Result.Failed("lightning address didn't answer")
        }
        if (msat < pay.minSendable) return Result.Failed("under their minimum of ${(pay.minSendable + 999) / 1000} sats")
        if (msat > pay.maxSendable) return Result.Failed("over their maximum")

        val pubkey = p.recipient.pubkey
        val zapRequest = if (pubkey != null && BoostPlan.zaps(p.recipient, pay.allowsNostr)) {
            val config = configStore.config.value
            val lists = nostrService.relayLists.value
            val relays = RelayGiven.zapReceiptRelays(
                ownRelay = config.nostrURL, feedRelays = config.activeFeedRelays,
                myInbox = lists[context.account.hex].orEmpty(), recipientInbox = lists[pubkey].orEmpty(),
            )
            val tags = ZapRequestTags.build(
                recipient = pubkey, relays = relays, amountMsat = msat, noteId = "", addressTag = null,
                addressRelay = "", itemTags = context.item.tags, lnurl = p.recipient.address,
            )
            val signed = try {
                nostrService.signEventAsync(
                    kind = 9734, content = ZapComment.content(context.message), tags = tags, lockedTo = context.account,
                )
            } catch (e: PostingAccount.AccountChangedException) {
                return Result.Failed(ACCOUNT_CHANGED)
            } catch (e: Exception) {
                if (e is kotlinx.coroutines.CancellationException) throw e
                null
            } ?: return Result.Failed("couldn't sign the zap")
            EventPublisher.serializeSignedEvent(signed)
        } else {
            null
        }
        val comment = if (zapRequest == null) {
            BoostPlan.comment(context.seconds, context.episode, context.message, pay.commentAllowed)
        } else {
            null
        }

        val invoice = try {
            LNURLService.fetchInvoice(callback = pay.callback, amountMsat = msat, zapRequest = zapRequest, comment = comment)
        } catch (e: Exception) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            return Result.Failed("no invoice")
        }
        // Never pay more than was asked.
        if (!ValueStreamPayer.invoiceMatches(invoice, msat)) return Result.Failed("their invoice didn't match")
        asking()
        return try {
            nwcService.payInvoice(invoice, started = wallet)
            if (zapRequest != null) sentZaps?.paid(context.account.hex, invoice, p.sats)
            Result.Paid
        } catch (e: Exception) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            outcome(e)
        }
    }

    companion object {
        private const val OPEN_KEY = "open"
        private val OPEN_LIST = ListSerializer(Open.serializer())

        const val MAY_STILL_PAY = "Your wallet didn't confirm all of your boost. It may still go " +
            "through, so check History before boosting again."

        /** An earlier boost for the same song may still be on its way. */
        const val ASK_AGAIN = "Your last boost here may still be on its way. Tap Send again to pay a second time."

        /** Why a boost was refused with no wallet to pay from. */
        const val NO_WALLET = "no wallet connected"

        /** Something went wrong before the wallet was asked. */
        const val STOPPED = "it stopped before it was sent"

        /** The account was switched after the tap: this zap isn't signed as the other one. */
        const val ACCOUNT_CHANGED = "not sent: you switched accounts"

        /** The wallet was disconnected or switched after the tap: the new one doesn't pay this. */
        const val WALLET_CHANGED = "not sent: your wallet was disconnected or switched"

        /** A wallet error: refused before paying is "not paid"; anything else may still settle and is never resent. */
        fun outcome(e: Exception): Result = when {
            e is NWCWalletChangedException -> Result.Failed(WALLET_CHANGED)
            e is NWCNotSentException -> Result.Failed("not paid")
            e is NWCWalletException && e.refusedBeforePaying -> Result.Failed(e.message ?: "not paid")
            e is NWCTimeoutException || e is NWCNoPreimageException -> Result.MayStillSettle
            else -> Result.MayStillSettle
        }
    }
}
