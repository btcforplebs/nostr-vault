package com.nostrvault.service.audio

import com.nostrvault.data.audio.AudioZapItem
import com.nostrvault.data.audio.BoostPlan
import com.nostrvault.data.audio.ZapRequestTags
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.service.EventPublisher
import com.nostrvault.service.LNURLService
import com.nostrvault.service.NWCNoPreimageException
import com.nostrvault.service.NWCNotSentException
import com.nostrvault.service.NWCTimeoutException
import com.nostrvault.service.NWCWalletException
import com.nostrvault.service.NostrService
import com.nostrvault.service.WalletStatus
import com.nostrvault.service.cashu.CashuException
import com.nostrvault.service.cashu.CashuWalletService
import com.nostrvault.service.cashu.ZapPayer
import com.nostrvault.util.RelayGiven
import com.nostrvault.util.ZapComment
import javax.inject.Inject
import javax.inject.Singleton

/**
 * Sends a boost (F4 design §4e), one payment per recipient from [BoostPlan.payments]. Each is a zap (signed 9734
 * naming the episode or song) when the recipient's LNURL takes zaps and we know their key, else an LNURL-pay with the
 * `"Boost @mm:ss · …"` comment. The invoice is checked for the exact amount and paid through [ZapPayer] from the
 * wallet [WalletStatus] names (NWC or the built-in wallet, Wallet › Zaps › "Pay zaps from"), refusing a melt fee
 * over 10%. With no wallet, nothing is sent and no network call is made. One recipient failing never stops the others.
 * Apple twin `Services/Audio/BoostSender.swift`.
 */
@Singleton
class BoostSender @Inject constructor(
    private val nostrService: NostrService,
    private val configStore: ConfigStore,
    private val zapPayer: ZapPayer,
    private val walletStatus: WalletStatus,
) {
    sealed interface Result {
        data object Paid : Result

        /** The wallet didn't answer: it may still pay. Never sent again here. */
        data object MayStillSettle : Result
        data class Failed(val why: String) : Result
    }

    data class Context(val episode: String, val seconds: Double, val message: String, val item: AudioZapItem)

    /** True when the built-in wallet pays the active account's zaps ([WalletStatus] payer). */
    fun paysWithCashu(): Boolean = walletStatus.current().payer == com.nostrvault.service.cashu.ZapWallet.CASHU

    suspend fun send(payments: List<BoostPlan.Payment>, context: Context): Map<String, Result> {
        val out = LinkedHashMap<String, Result>()
        for (p in payments) out[p.recipient.address] = send(p, context)
        return out
    }

    private suspend fun send(p: BoostPlan.Payment, context: Context): Result {
        val msat = p.sats * 1000
        val account = nostrService.activeHexPubkey
        // The wallet that exists pays; never PayZapsWith's NWC fallback (a Cashu-only
        // account would fail). No wallet: refuse before any lookup, as ZapSendService does.
        val payer = walletStatus.current().payer ?: return Result.Failed(NO_WALLET)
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
                myInbox = lists[account].orEmpty(), recipientInbox = lists[pubkey].orEmpty(),
            )
            val tags = ZapRequestTags.build(
                recipient = pubkey, relays = relays, amountMsat = msat, noteId = "", addressTag = null,
                addressRelay = "", itemTags = context.item.tags, lnurl = p.recipient.address,
            )
            val signed = try {
                nostrService.signEventAsync(kind = 9734, content = ZapComment.content(context.message), tags = tags)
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
            zapPayer.pay(invoice, account, pinned = payer, maxFeeShare = ValueStreamLedger.MAX_FEE_SHARE)
            Result.Paid
        } catch (e: Exception) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            outcome(e)
        }
    }

    companion object {
        /** Why a boost was refused with no wallet to pay from. */
        const val NO_WALLET = "no wallet connected"

        /** A wallet error: refused before paying is "not paid"; anything else may still settle and is never resent. */
        fun outcome(e: Exception): Result = when {
            e is CashuException && e.code == CashuWalletService.FEE_TOO_HIGH -> Result.Failed("fee over 10%")
            e is CashuException && e.refusedBeforePaying -> Result.Failed(e.userMessage)
            e is NWCNotSentException -> Result.Failed("not paid")
            e is NWCWalletException && e.refusedBeforePaying -> Result.Failed(e.message ?: "not paid")
            e is NWCTimeoutException || e is NWCNoPreimageException -> Result.MayStillSettle
            e is CashuException && e.mayStillSettle -> Result.MayStillSettle
            else -> Result.MayStillSettle
        }
    }
}
