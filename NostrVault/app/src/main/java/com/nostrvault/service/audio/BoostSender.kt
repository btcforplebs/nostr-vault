package com.nostrvault.service.audio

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
import com.nostrvault.service.NWCWalletException
import com.nostrvault.service.NostrService
import com.nostrvault.service.WalletStatus
import com.nostrvault.service.NWCService
import com.nostrvault.util.RelayGiven
import com.nostrvault.util.ZapComment
import javax.inject.Inject
import javax.inject.Singleton

/**
 * Sends a boost (F4 design §4e), one payment per recipient from [BoostPlan.payments]. Each is a zap (signed 9734
 * naming the episode or song) when the recipient's LNURL takes zaps and we know their key, else an LNURL-pay with the
 * `"Boost @mm:ss · …"` comment. The invoice is checked for the exact amount and paid by the linked NWC wallet
 * ([WalletStatus]). With no wallet, nothing is sent and no network call is made. One recipient failing never stops the others.
 * The account at the tap signs every zap, or that zap isn't sent. A switch doesn't stop payments that carry no
 * signature: the phone has one wallet, whichever account is active.
 * Apple twin `Services/Audio/BoostSender.swift`.
 */
@Singleton
class BoostSender @Inject constructor(
    private val nostrService: NostrService,
    private val configStore: ConfigStore,
    private val nwcService: NWCService,
    private val walletStatus: WalletStatus,
) {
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

    suspend fun send(payments: List<BoostPlan.Payment>, context: Context): Map<String, Result> {
        val out = LinkedHashMap<String, Result>()
        for (p in payments) out[p.recipient.address] = send(p, context)
        return out
    }

    private suspend fun send(p: BoostPlan.Payment, context: Context): Result {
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
        return try {
            nwcService.payInvoice(invoice)
            Result.Paid
        } catch (e: Exception) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            outcome(e)
        }
    }

    companion object {
        /** Why a boost was refused with no wallet to pay from. */
        const val NO_WALLET = "no wallet connected"

        /** The account was switched after the tap: this zap isn't signed as the other one. */
        const val ACCOUNT_CHANGED = "not sent: you switched accounts"

        /** A wallet error: refused before paying is "not paid"; anything else may still settle and is never resent. */
        fun outcome(e: Exception): Result = when {
            e is NWCNotSentException -> Result.Failed("not paid")
            e is NWCWalletException && e.refusedBeforePaying -> Result.Failed(e.message ?: "not paid")
            e is NWCTimeoutException || e is NWCNoPreimageException -> Result.MayStillSettle
            else -> Result.MayStillSettle
        }
    }
}
