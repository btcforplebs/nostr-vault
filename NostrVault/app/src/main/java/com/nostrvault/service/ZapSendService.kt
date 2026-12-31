package com.nostrvault.service

import android.util.Log
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.PostingAccount
import com.nostrvault.util.Bolt11
import com.nostrvault.util.RelayGiven
import com.nostrvault.ui.notification.NotificationManager
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.selects.select
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.add
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import javax.inject.Inject
import javax.inject.Singleton

/**
 * NIP-57 zap sending: LNURL resolution -> signed kind-9734 zap request ->
 * invoice fetch -> NWC payment. Port of iOS ZapService.swift (the receipt
 * parser lives in ZapService.kt).
 */
@Singleton
class ZapSendService @Inject constructor(
    private val nostrService: NostrService,
    private val nwcService: NWCService,
    private val configStore: ConfigStore,
    private val feedService: FeedService,
    private val notificationManager: NotificationManager,
    /** Whether a wallet is linked (D-W1). Null (tests) falls back to the NWC link. */
    private val walletStatus: WalletStatus? = null,
    /** This phone's log of zaps that were paid, for the dashboard. Null in tests that don't look at it. */
    private val sentZaps: SentZapLog? = null,
) {
    /** Zaps waiting on their wallet or receipt ([PendingZaps]). */
    internal val pendingZaps = PendingZaps()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    companion object {
        /**
         * A wallet error whose code doesn't prove the wallet refused before
         * paying (PAYMENT_FAILED, INTERNAL, OTHER, unknown) may still settle:
         * treat it like no proof, so the zap isn't offered again and paid twice.
         * The wallet's own words go along, for the pill ([WalletWords]).
         */
        internal fun paymentAfterError(e: Exception): Payment =
            if (NWCService.mayStillSettle(e)) {
                Payment.Unconfirmed(walletSilent = false, walletSaid = (e as? NWCWalletException)?.let(WalletWords::of))
            } else {
                Payment.Failed(e)
            }

        private const val TAG = "ZapSendService"
        private const val MAX_ZAP_SATS = 10_000_000
        /** The longest a zap waits for the recipient's newest profile before using the cached one. */
        private const val ZAP_PROFILE_WAIT_MS = 5_000L
    }

    sealed class ZapError(message: String) : Exception(message) {
        class NoLightningAddress : ZapError("Author has no lightning address")
        class NoWallet : ZapError("No wallet connected. Connect one on the Wallet screen.")
        class LnurlFailed : ZapError("Failed to resolve lightning address")
        class SignFailed : ZapError("Failed to sign zap request")
        class InvoiceFailed : ZapError("Failed to fetch invoice from provider")
        /** The provider's invoice is not for the amount the user chose; nothing was paid. */
        class WrongInvoiceAmount : ZapError("The provider returned an invoice for a different amount, so nothing was sent.")
        /** [notPaid]: the wallet never paid (it was never asked, or refused), so trying again can't pay twice. */
        class PaymentFailed(val detail: String, val notPaid: Boolean = false) : ZapError("Payment failed: $detail")
        /** Sent, but the wallet never confirmed: not a failure. Its receipt may still light the bolt (ZapConfirm). */
        class MayStillArrive(said: String? = null) : ZapError(said ?: "Sent. Your wallet hasn't confirmed yet, so it may still arrive.")
        /** The account was switched after the tap: the zap is not sent as the other one. */
        class AccountChanged : ZapError("The account changed before the zap was sent, so nothing was paid. Switch back and zap again.")
        /** A zap on this note is still pending; a second tap sends another (PendingZaps). */
        class StillPending : ZapError("Your last zap here may still be on its way. Tap zap again to send another.")
    }

    /** The outcome of asking the wallet, or of seeing the receipt first. */
    internal sealed interface Payment {
        data object Paid : Payment
        /**
         * [walletSilent]: the wallet never answered at all (no reply in the whole wait).
         * [walletSaid]: it answered with an error that may still settle; its words, cleaned.
         */
        data class Unconfirmed(val walletSilent: Boolean, val walletSaid: String? = null) : Payment
        data class Failed(val error: Exception) : Payment
    }

    /**
     * Execute a full zap. [noteId] must be the effective (inner) event id for
     * reposts — see FeedNote.effectiveEventId. Returns success once the wallet
     * has paid; the kind-9735 receipt then propagates via relays and is picked
     * up by the existing FeedService 9735 ingestion.
     */
    /**
     * @param addressTag the NIP-01 addressable identifier to attribute the zap
     *   to, e.g. `30311:<host>:<d>` for a live stream. Live clients read the
     *   `a` tag to decide which room a zap belongs in — without it the zap
     *   pays the host but never appears in the stream's chat.
     * @param extraReceiptRelays relays someone else needs to find the receipt
     *   on: a gated article's key server reads the relays its author named in
     *   the `zap` tags. They go first in the `relays` tag (never cut by the
     *   cap), and the first one is the `a` tag's relay hint. When given, the
     *   live-stream relays are not added: the zap is for that article, not a
     *   room. iOS ZapService.zapNote(..., extraReceiptRelays:).
     */
    suspend fun zapNote(
        noteId: String,
        notePubkey: String,
        amountSats: Int,
        message: String = "",
        addressTag: String? = null,
        extraReceiptRelays: List<String> = emptyList(),
        /** The song or podcast item the zap names (Audio plan B8), next to the person it pays. */
        item: com.nostrvault.data.audio.AudioZapItem? = null,
        /** The wallet from the tap when one tap pays several zaps; null reads the one linked now. */
        started: PayingWallet? = null,
    ): Result<Unit> {
        if (amountSats <= 0) {
            return Result.failure(ZapError.PaymentFailed("Zap amount must be greater than 0", notPaid = true))
        }
        if (amountSats > MAX_ZAP_SATS) {
            return Result.failure(ZapError.PaymentFailed("Zap amount exceeds safety limit", notPaid = true))
        }
        // The account at the tap signs the zap: the lookups below take seconds, enough for a switch.
        val lock = nostrService.lockPostingAccount()
        // The NWC wallet linked now pays, or nothing does; with none linked the zap is refused.
        val config = configStore.config.value
        val wallet = started ?: PayingWallet.of(config)
        if (!wallet.holds(config)) return Result.failure(ZapError.PaymentFailed(NWCWalletChangedException.WORDS, notPaid = true))
        if (!hasZapWallet(walletStatus?.current(), config.nwcURI)) return Result.failure(ZapError.NoWallet())
        val pendingKey = com.nostrvault.data.audio.ZapRequestTags.pendingKey(noteId, item?.pendingItem, notePubkey)
        val claim = pendingZaps.claim(pendingKey) ?: return Result.failure(ZapError.StillPending())
        return try {
            sendClaimed(claim, lock, config, wallet, noteId, notePubkey, amountSats, message, addressTag, extraReceiptRelays, item)
        } finally {
            // Failed or cancelled before the wallet was asked: the note can be zapped again at once.
            claim.release()
        }
    }

    /** [zapNote] once its key is claimed. */
    private suspend fun sendClaimed(
        claim: PendingZaps.Claim,
        lock: PostingAccount.Lock,
        config: com.nostrvault.relay.HavenConfig,
        wallet: PayingWallet,
        noteId: String,
        notePubkey: String,
        amountSats: Int,
        message: String,
        addressTag: String?,
        extraReceiptRelays: List<String>,
        item: com.nostrvault.data.audio.AudioZapItem?,
    ): Result<Unit> {
        val amountMsat = amountSats.toLong() * 1000

        // 1. Resolve the recipient's lightning address (LUD-16 or LUD-06),
        //    asked fresh of their own relays and the indexers: the cached
        //    copy can hold an address they've since changed.
        val profile = freshZapProfile(notePubkey) ?: nostrService.profiles.value[notePubkey]
        //    lud16 when set, else lud06 (ZapAddress).
        val zapAddress = ZapAddress.of(profile) ?: return Result.failure(ZapError.NoLightningAddress())
        val lnurlResponse = try {
            ZapAddress.resolve(zapAddress)
        } catch (e: Exception) {
            Log.w(TAG, "LNURL resolution failed: ${e.message}")
            return Result.failure(ZapError.LnurlFailed())
        }

        if (amountMsat < lnurlResponse.minSendable || amountMsat > lnurlResponse.maxSendable) {
            val min = lnurlResponse.minSendable / 1000
            val max = lnurlResponse.maxSendable / 1000
            return Result.failure(ZapError.PaymentFailed("Amount outside provider limits ($min–$max sats)", notPaid = true))
        }

        // 2. Sign the kind-9734 zap request (only when the provider supports
        // NIP-57; otherwise pay a plain invoice with no receipt).
        var receiptRelays: List<String> = emptyList()
        val requestedAt = System.currentTimeMillis() / 1000
        val zapRequestJson = if (lnurlResponse.allowsNostr == true) {
            val lnurlTag = ZapAddress.bare(zapAddress)
            // The provider publishes the receipt to these relays, so they must
            // be ones it can reach and that get read: the relays Given and the
            // feed query, your published inbox, and the recipient's inbox
            // (iOS #296). A phone-local relay is left out; no provider reaches it.
            val relayLists = nostrService.relayLists.value
            val relayList = buildList {
                addAll(
                    RelayGiven.zapReceiptRelays(
                        ownRelay = config.nostrURL,
                        feedRelays = config.activeFeedRelays,
                        myInbox = relayLists[nostrService.activeHexPubkey].orEmpty(),
                        recipientInbox = relayLists[notePubkey].orEmpty(),
                        extra = extraReceiptRelays,
                    ),
                )
                // A stream zap has to be published where the room is watching,
                // or the receipt never shows up in its chat.
                if (addressTag != null && extraReceiptRelays.isEmpty()) addAll(LiveChatService.STREAMING_RELAYS)
            }.distinct()
            receiptRelays = relayList
            val tags = com.nostrvault.data.audio.ZapRequestTags.build(
                recipient = notePubkey, relays = relayList, amountMsat = amountMsat, noteId = noteId,
                addressTag = addressTag,
                addressRelay = extraReceiptRelays.firstOrNull() ?: LiveChatService.STREAMING_RELAYS.first(),
                itemTags = item?.tags.orEmpty(), lnurl = lnurlTag,
            )
            val signed = try {
                nostrService.signEventAsync(kind = 9734, content = com.nostrvault.util.ZapComment.content(message), tags = tags, lockedTo = lock)
            } catch (e: PostingAccount.AccountChangedException) {
                return Result.failure(ZapError.AccountChanged())
            } catch (e: Exception) {
                Log.w(TAG, "Zap request signing failed: ${e.message}")
                null
            } ?: return Result.failure(ZapError.SignFailed())
            eventToWireJson(signed)
        } else null

        // 3. Fetch the BOLT-11 invoice.
        val invoice = try {
            LNURLService.fetchInvoice(
                callback = lnurlResponse.callback,
                amountMsat = amountMsat,
                zapRequest = zapRequestJson,
            )
        } catch (e: Exception) {
            Log.w(TAG, "Invoice fetch failed: ${e.message}")
            return Result.failure(ZapError.InvoiceFailed())
        }

        // LUD-06 / NIP-57: never pay an invoice for a different amount than
        // the one asked for. A provider that swaps it is broken or stealing,
        // and the wallet would pay up to its whole budget. Exact msat, the
        // same check the wallet's own pay paths make (WalletScreen.kt).
        if (Bolt11.msat(invoice) != amountMsat) {
            Log.w(TAG, "Invoice amount mismatch, not paying")
            return Result.failure(ZapError.WrongInvoiceAmount())
        }

        // 4. Pay through the NWC wallet, and watch for the zap's own receipt meanwhile: either
        // one proves it went (ZapConfirm). Only a receipt-carrying zap can be
        // watched; a plain invoice has only the wallet's word.
        val receipt = receiptRelays.takeIf { zapRequestJson != null && it.isNotEmpty() }
            ?.let { relays -> ReceiptWatch(invoice, ZapConfirm.receiptFilter(notePubkey, noteId, requestedAt), relays) }
        // Last check before money moves: the account that tapped is the one that signs the zap, and
        // a switch would send it as someone else. A plain invoice had no signing step to check this.
        try {
            nostrService.requireStillPostingAs(lock, eventPubkey = null)
        } catch (e: PostingAccount.AccountChangedException) {
            return Result.failure(ZapError.AccountChanged())
        }
        val payment = try {
            pay(invoice, receipt, zapRequestJson, wallet)
        } finally {
            claim.answered()
        }
        return when (payment) {
            Payment.Paid -> {
                Log.i(TAG, "Zap paid ($amountSats sats)")
                claim.end()
                sentZaps?.paid(lock.hex, invoice, amountSats.toLong())
                // Optimistic local bump; the real kind-9735 receipt overwrites this
                // when the engagement subscriptions next ingest it.
                feedService.zapNote(noteId, amountSats.toLong())
                Result.success(Unit)
            }
            is Payment.Unconfirmed -> {
                Log.i(TAG, "Zap sent, wallet unconfirmed; watching for its receipt")
                val said = payment.walletSaid
                if (receipt != null) {
                    watchLate(receipt, claim, lock, noteId, notePubkey, amountSats, payment.walletSilent, wallet, said)
                }
                Result.failure(ZapError.MayStillArrive(said?.let { WalletAppText.walletSaid(wallet.app, it) }))
            }
            is Payment.Failed -> {
                claim.end()
                val e = payment.error
                Log.w(TAG, "Zap payment failed: ${e.message}")
                val notPaid = e is NWCNotSentException || (e is NWCWalletException && e.refusedBeforePaying)
                val shown = e.message ?: "unknown error"
                Result.failure(ZapError.PaymentFailed(shown, notPaid))
            }
        }
    }

    /** Where and how to find a zap's receipt. */
    private class ReceiptWatch(val invoice: String, val filter: String, val relays: List<String>)

    /**
     * The wallet's answer, or the receipt if it comes first. No answer within
     * the wallet wait, or one without a preimage, is [Payment.Unconfirmed].
     */
    /** [pubkey]'s newest profile, or null when none came back within [ZAP_PROFILE_WAIT_MS]. */
    private suspend fun freshZapProfile(pubkey: String): com.nostrvault.data.model.FeedProfile? = try {
        kotlinx.coroutines.withTimeoutOrNull(ZAP_PROFILE_WAIT_MS) {
            nostrService.refreshAuthorProfile(pubkey, force = true, timeoutMs = 3_000)
        }
    } catch (e: kotlin.coroutines.cancellation.CancellationException) {
        throw e
    } catch (e: Exception) {
        Log.w(TAG, "Fresh profile before zap failed: ${e.message}")
        null
    }

    private suspend fun pay(invoice: String, receipt: ReceiptWatch?, zapRequest: String?, started: PayingWallet): Payment = coroutineScope {
        val wallet = async {
            try {
                // The zap's note goes along with the payment (NIP-47 metadata.nostr).
                nwcService.payInvoice(invoice, zapRequest, started = started)
                Payment.Paid
            } catch (e: NWCTimeoutException) {
                Payment.Unconfirmed(walletSilent = true)
            } catch (e: NWCNoPreimageException) {
                Payment.Unconfirmed(walletSilent = false)
            } catch (e: Exception) {
                if (e is kotlinx.coroutines.CancellationException) throw e
                paymentAfterError(e)
            }
        }
        if (receipt == null) return@coroutineScope wallet.await()
        // Never completes unless the receipt shows up; cancelled with the wallet's answer.
        val seen = async {
            while (!receiptSeen(receipt)) delay(ZapConfirm.RECEIPT_POLL_MS)
            Payment.Paid
        }
        val first = select<Payment> {
            wallet.onAwait { it }
            seen.onAwait { it }
        }
        wallet.cancel()
        seen.cancel()
        first
    }

    private suspend fun receiptSeen(watch: ReceiptWatch): Boolean = try {
        nostrService.queryRawEvents(listOf(watch.filter), watch.relays, ZapConfirm.RECEIPT_QUERY_MS)
            .any { ZapConfirm.receiptPaysInvoice(it, watch.invoice) }
    } catch (e: Exception) {
        if (e is kotlinx.coroutines.CancellationException) throw e
        false
    }

    /**
     * The wallet never confirmed: keep looking for the receipt a while longer.
     * Seen, the bolt lights and a "Zapped" pill says so. Not seen, and the
     * wallet never answered at all: the request was lost (a phone wallet like
     * Minibits that the push never woke, or Zeus swiped away), so a pill says so plainly instead of
     * "may still arrive" for good. A wallet that answered without proof keeps
     * the old quiet ending. With [wallet] unlinked since, nothing proves it never got the zap, so
     * the pill says to check it, never "zap again". A wallet that answered with an error
     * ([walletSaid], e.g. Zeus's "Rate limit exceeded") is given up on after
     * [ZapConfirm.ERROR_RECEIPT_WATCH_MS] with a grey "not confirmed yet" pill; its hold on the
     * note is left to run out by itself ([PendingZaps.PENDING_MS]), so zapping it again still asks
     * first (INVALID_INVOICE can mean "payment in progress" in Zeus).
     */
    private fun watchLate(
        watch: ReceiptWatch,
        claim: PendingZaps.Claim,
        lock: PostingAccount.Lock,
        noteId: String,
        notePubkey: String,
        amountSats: Int,
        walletSilent: Boolean,
        wallet: PayingWallet,
        walletSaid: String? = null,
    ) {
        scope.launch {
            val watchMs = if (walletSaid != null) ZapConfirm.ERROR_RECEIPT_WATCH_MS else ZapConfirm.RECEIPT_WATCH_MS
            val seen = withTimeoutOrNull(watchMs) {
                while (!receiptSeen(watch)) delay(ZapConfirm.RECEIPT_POLL_MS)
                true
            } == true
            val name = nostrService.profiles.value[notePubkey]?.bestName ?: notePubkey.take(8)
            if (!seen && walletSaid != null) {
                Log.i(TAG, "Zap the wallet answered with an error: no receipt, giving up")
                notificationManager.zapNotConfirmed(name)
                return@launch
            }
            claim.end()
            if (!seen) {
                if (walletSilent) {
                    Log.i(TAG, "Zap never answered and no receipt")
                    val app = wallet.appIfUnanswered(configStore.config.value)
                    notificationManager.zapNeverArrived(name, amountSats, WalletAppText.zapNeverArrived(app))
                }
                return@launch
            }
            Log.i(TAG, "Zap confirmed by its receipt")
            sentZaps?.paid(lock.hex, watch.invoice, amountSats.toLong())
            feedService.zapNote(noteId, amountSats.toLong())
            notificationManager.zapConfirmedLater(name, amountSats)
            ZapPaidSignal.paidLater(noteId)
        }
    }

    /** Serialize a signed event to wire-format JSON (snake_case created_at). */
    private fun eventToWireJson(event: NostrEvent): String = buildJsonObject {
        put("id", event.id)
        put("pubkey", event.pubkey)
        put("created_at", event.createdAt)
        put("kind", event.kind)
        put("tags", buildJsonArray {
            event.tags.forEach { tag -> add(buildJsonArray { tag.forEach { add(it) } }) }
        })
        put("content", event.content)
        put("sig", event.sig)
    }.toString()
}

/**
 * Whether a zap has a wallet to pay from: [state]'s NWC link, or with no
 * status (tests) the NWC link when one is saved. False: the zap is refused.
 */
internal fun hasZapWallet(state: WalletState?, nwcURI: String?): Boolean =
    state?.hasNWC ?: !nwcURI.isNullOrBlank()
