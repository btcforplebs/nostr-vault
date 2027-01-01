package com.nostrvault.service

import android.util.Log
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.remote.WebSocketClient
import com.nostrvault.relay.HavenBridge
import com.nostrvault.relay.LogStore
import com.nostrvault.relay.RelayLogParser
import com.nostrvault.util.Bolt11
import com.nostrvault.util.WalletTransaction
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.combine
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.*
import java.net.URL
import java.net.URLDecoder
import javax.inject.Inject
import javax.inject.Singleton

/**
 * NIP-47 Nostr Wallet Connect service.
 * Handles remote wallet interactions (pay invoice, get balance, make invoice)
 * via encrypted Nostr events over relays.
 *
 * Port of NWCService.swift.
 */
@Singleton
class NWCService @Inject constructor(
    private val configStore: ConfigStore,
    /** The in-app log (Settings > Logs), for a wallet timeout's warning. */
    private val logStore: LogStore = LogStore(),
) {
    companion object {
        /**
         * The preimage proving a pay_invoice reply paid. A preimage wins over
         * an error in the same reply (proof of payment). Otherwise a wallet
         * error throws [NWCWalletException], and a reply with neither throws
         * [NWCNoPreimageException]: nothing proves it paid, so it is never
         * counted as paid.
         */
        internal fun paidPreimage(response: NWCResponse, bolt11: String): String {
            val preimage = (response.result?.get("preimage") as? JsonPrimitive)
                ?.takeIf { it.isString }?.content?.trim()
            if (!preimage.isNullOrEmpty()) {
                // Only the preimage that hashes to the invoice's payment hash proves payment.
                if (preimageMatches(preimage, bolt11)) return preimage
                throw NWCNoPreimageException()
            }
            response.error?.let { throw NWCWalletException(it.code, it.message.ifBlank { it.code }) }
            throw NWCNoPreimageException()
        }

        /**
         * The request went out and nothing proved it failed: the wallet may be
         * paying right now. A screen must not offer Send again (a retry fetches
         * a new invoice and could pay twice). A wallet error counts too unless
         * its code says the wallet refused before paying (PAYMENT_FAILED,
         * INTERNAL, OTHER and unknown codes may still settle). Twin of
         * NWCError.mayStillSettle (#3237).
         */
        fun mayStillSettle(e: Throwable): Boolean = when (e) {
            is NWCTimeoutException, is NWCNoPreimageException -> true
            is NWCWalletException -> !e.refusedBeforePaying
            else -> false
        }

        /** True when sha256(hex [preimage]) is [bolt11]'s payment hash. False if either can't be read. */
        internal fun preimageMatches(preimage: String, bolt11: String): Boolean {
            val hash = Bolt11.paymentHash(bolt11) ?: return false
            val p = preimage.lowercase()
            if (p.length != 64 || p.any { it !in "0123456789abcdef" }) return false
            val bytes = ByteArray(32) { i -> p.substring(i * 2, i * 2 + 2).toInt(16).toByte() }
            val digest = java.security.MessageDigest.getInstance("SHA-256").digest(bytes)
            return digest.joinToString("") { "%02x".format(it) } == hash.lowercase()
        }

        /**
         * True when [event] is the wallet's reply to our request: kind 23195,
         * signed by [walletPubkey], tagged `e` = [requestId], with a valid
         * signature. Anything else on the socket is ignored, so a relay can't
         * finish a request with a reply the wallet never sent.
         */
        internal fun isWalletReply(
            event: JsonObject,
            walletPubkey: String,
            requestId: String,
            verify: (String) -> Boolean = HavenBridge::verifyEvent,
        ): Boolean {
            if (event["kind"]?.jsonPrimitive?.intOrNull != RESPONSE_KIND) return false
            val author = (event["pubkey"] as? JsonPrimitive)?.contentOrNull ?: return false
            if (!author.equals(walletPubkey, ignoreCase = true)) return false
            val tags = event["tags"] as? JsonArray ?: return false
            val tagsRequest = tags.any { t ->
                val a = t as? JsonArray ?: return@any false
                a.size >= 2 &&
                    (a[0] as? JsonPrimitive)?.contentOrNull == "e" &&
                    (a[1] as? JsonPrimitive)?.contentOrNull.equals(requestId, ignoreCase = true)
            }
            if (!tagsRequest) return false
            return verify(event.toString())
        }

        private const val TAG = "NWCService"

        /** The wallet-timeout warning's text: no link, keys or note text, only counts and states. */
        internal fun timeoutWarning(sent: Boolean, state: WebSocketClient.ConnectionState, counts: String): String =
            "Wallet request timed out (sent=$sent, socket=${state.name.lowercase()}); $counts"
        private const val REQUEST_KIND = 23194
        private const val RESPONSE_KIND = 23195
        /** Reads wait for a phone wallet's push wake (Minibits, [MinibitsNwc.READ_MS]); was 15 s. */
        private const val TIMEOUT_MS = MinibitsNwc.READ_MS
    }

    private val json = Json { ignoreUnknownKeys = true }

    /** The engine's; a test has no engine and puts its own here. */
    internal var publicKeyOf: (secret: String) -> String? = { HavenBridge.getPublicKey(it) }

    // ══════════════════════════════════════════════════════════════════
    // URI Parsing
    // ══════════════════════════════════════════════════════════════════

    data class NWCConnectionData(
        val relayURL: String,
        val secret: String,
        val pubkey: String,
    )

    fun parseURI(uri: String): NWCConnectionData? {
        val cleaned = uri
            .replace("nostr+walletconnect://", "")
            .replace("nostr+walletconnect:", "")

        val parts = cleaned.split("?", limit = 2)
        if (parts.size < 2) return null

        val pubkey = parts[0]
        val params = parts[1].split("&").associate { param ->
            val kv = param.split("=", limit = 2)
            if (kv.size == 2) {
                // A cut-off or mistyped link can end in a broken %: then it isn't a wallet link.
                val value = runCatching { URLDecoder.decode(kv[1], "UTF-8") }.getOrNull() ?: return null
                kv[0] to value
            } else {
                kv[0] to ""
            }
        }

        val relay = params["relay"] ?: return null
        val secret = params["secret"] ?: return null

        return NWCConnectionData(relayURL = relay, secret = secret, pubkey = pubkey)
    }

    // ══════════════════════════════════════════════════════════════════
    // Wallet operations
    // ══════════════════════════════════════════════════════════════════

    /**
     * Pay a Lightning invoice via NWC.
     * @param zapRequest a zap's signed kind-9734 JSON, exactly as sent to the
     *   LNURL callback. It goes along as NIP-47 `metadata.nostr`, so the wallet
     *   keeps the zap's note on the payment (Minibits checks its hash against
     *   the invoice, so it must be byte for byte the same string).
     * @param personAsked a zap or payment the person made. On a Zeus link it
     *   shows the Open Zeus pill when Zeus is slow and re-sends on return
     *   ([ZeusWait]); background streaming payments pass false.
     * @param started the wallet the payment began with, read at the tap. It pays, or nothing
     *   does: once it is disconnected or switched, a request not out yet never goes out
     *   ([NWCWalletChangedException]). Without it, the wallet linked now.
     * @return the preimage; throws when the wallet did not prove the payment ([paidPreimage])
     */
    suspend fun payInvoice(
        bolt11: String,
        zapRequest: String? = null,
        personAsked: Boolean = true,
        started: PayingWallet? = null,
    ): String {
        // Read here, before the first wait: a switch from now on can't change who pays.
        val linked = configStore.config.value
        val wallet = started ?: PayingWallet.of(linked)
        if (!wallet.holds(linked)) throw NWCWalletChangedException()
        return withContext(Dispatchers.IO) { payFrom(wallet, bolt11, zapRequest, personAsked) }
    }

    private suspend fun payFrom(wallet: PayingWallet, bolt11: String, zapRequest: String?, personAsked: Boolean): String {
        val request = NWCRequest(
            method = "pay_invoice",
            params = NWCParams(
                invoice = bolt11,
                metadata = zapRequest?.let { z -> buildJsonObject { put("nostr", z) } },
            ),
        )
        // A phone wallet or a slow route can take well over 15 s; the zap's
        // receipt still confirms it after this (ZapConfirm).
        val payload = json.encodeToString(NWCRequest.serializer(), request)
        val zeus = ZeusWait.shared.takeIf { personAsked && wallet.app == WalletApp.ZEUS }
        val uri = wallet.uri ?: throw NWCNotSentException("No NWC connection configured")
        val response = try {
            if (zeus == null) {
                sendNWCRequest(payload, ZapConfirm.WALLET_WAIT_MS, uri, wallet = wallet)
            } else {
                zeus.around { sendNWCRequest(payload, ZapConfirm.WALLET_WAIT_MS, uri, zeus, wallet) }
            }
        } catch (e: NWCTimeoutException) {
            if (e.sent) throw e
            throw NWCNotSentException("Couldn't reach your wallet, so nothing was paid.")
        }
        return paidPreimage(response, bolt11)
    }

    /**
     * Get wallet balance in millisatoshis. [uri] asks a link that isn't saved
     * yet (the Wallet screen tests a pasted link before keeping it).
     */
    suspend fun getBalance(uri: String? = null, timeoutMs: Long = TIMEOUT_MS): Long = withContext(Dispatchers.IO) {
        val request = NWCRequest(method = "get_balance")
        val response = sendNWCRequest(json.encodeToString(NWCRequest.serializer(), request), timeoutMs, uri)

        val balance = response.result?.get("balance")
        if (balance != null) {
            return@withContext extractLongValue(balance)
        }
        // Typed, so a pay-only link (RESTRICTED / NOT_IMPLEMENTED) reads as
        // "the wallet answered", not "no reply".
        response.error?.let { throw NWCWalletException(it.code, it.message.ifBlank { it.code }) }
        0L
    }

    /**
     * Create a Lightning invoice for receiving payments.
     * @return BOLT11 invoice string
     */
    suspend fun makeInvoice(
        amountMsats: Long,
        description: String? = null,
        expiry: Int? = null,
    ): String = withContext(Dispatchers.IO) {
        val request = NWCRequest(
            method = "make_invoice",
            params = NWCParams(
                amount = amountMsats,
                description = description,
                expiry = expiry,
            ),
        )
        val response = sendNWCRequest(request)

        val invoice = response.result?.get("invoice")
        if (invoice != null) {
            return@withContext extractStringValue(invoice)
        }
        response.error?.let { throw NWCException(it.message) }
        throw NWCException("No invoice in response")
    }

    /**
     * One page of the wallet's payment history, newest first (NIP-47
     * `list_transactions`). Throws [NWCWalletException] with
     * [NWCWalletException.isUnsupported] when the wallet or this connection
     * does not share history. [uri] asks that link's wallet, not the linked one.
     */
    suspend fun listTransactions(limit: Int = 20, offset: Int = 0, uri: String? = null): List<WalletTransaction> =
        withContext(Dispatchers.IO) {
            val payload = buildJsonObject {
                put("method", "list_transactions")
                putJsonObject("params") {
                    put("limit", limit)
                    put("offset", offset)
                    put("unpaid", false)
                }
            }
            val response = sendNWCRequest(payload.toString(), uri = uri)
            response.error?.let { throw NWCWalletException(it.code, it.message.ifBlank { it.code }) }
            val raw = response.result?.get("transactions") as? JsonArray ?: JsonArray(emptyList())
            WalletTransaction.merge(
                emptyList(),
                raw.mapNotNull { (it as? JsonObject)?.let(WalletTransaction::fromNip47) },
            )
        }

    // ══════════════════════════════════════════════════════════════════
    // Core NWC request/response
    // ══════════════════════════════════════════════════════════════════

    /**
     * One warning when a wallet request times out, to logcat and the in-app log:
     * whether it went out, the socket's state and the OkHttp call counts (a queued
     * wallet call is the 01-01 cause). Never the link, keys or the request itself.
     */
    internal fun warnTimeout(sent: Boolean, state: WebSocketClient.ConnectionState) {
        val line = timeoutWarning(sent, state, WebSocketClient.callCounts())
        Log.w(TAG, line)
        runCatching { logStore.addEntry(RelayLogParser.LogEntry(level = "WARN", message = line)) }
    }

    private suspend fun sendNWCRequest(request: NWCRequest, timeoutMs: Long = TIMEOUT_MS): NWCResponse =
        sendNWCRequest(json.encodeToString(NWCRequest.serializer(), request), timeoutMs)

    /**
     * Sends one already-encoded NIP-47 request payload and awaits its reply, for up to [timeoutMs].
     * It goes out once the relay's socket is open, so one that never opened
     * sent nothing ([NWCTimeoutException.sent]) and nothing leaves later.
     * With [zeusWait], each return to the app re-publishes the same signed
     * event while no reply has come, and the wait starts over ([ZeusWait]).
     * With [wallet], nothing goes out once that wallet isn't the linked one any more.
     */
    private suspend fun sendNWCRequest(
        payloadJson: String,
        timeoutMs: Long = TIMEOUT_MS,
        uri: String? = null,
        zeusWait: ZeusWait? = null,
        wallet: PayingWallet? = null,
    ): NWCResponse {
        val connectionUri = uri ?: configStore.config.value.nwcURI
            ?: throw NWCNotSentException("No NWC connection configured")
        val connection = parseURI(connectionUri)
            ?: throw NWCNotSentException("Invalid NWC URI")

        // Derive pubkey from secret
        val localPubkey = publicKeyOf(connection.secret)
            ?: throw NWCNotSentException("Failed to derive public key")

        // Encrypt request payload
        val encrypted = NIP04Service.encrypt(payloadJson, connection.pubkey, connection.secret)
            ?: throw NWCNotSentException("Encryption failed")

        // Build kind 23194 event
        val tags = listOf(listOf("p", connection.pubkey))
        val eventJson = EventPublisher.buildUnsignedEvent(
            kind = REQUEST_KIND,
            content = encrypted,
            tags = tags,
            pubkey = localPubkey,
        )
        val signedJson = EventPublisher.signWithGoBackend(eventJson, connection.secret)
            ?: throw NWCNotSentException("Signing failed")

        val signedEvent = json.parseToJsonElement(signedJson).jsonObject
        val eventId = signedEvent["id"]?.jsonPrimitive?.contentOrNull ?: throw NWCNotSentException("No event ID")

        // Send via WebSocket and await response
        return suspendCancellableCoroutine { cont ->
            val completed = java.util.concurrent.atomic.AtomicBoolean(false)

            val nwcScope = CoroutineScope(Dispatchers.IO + SupervisorJob())
            val client = WebSocketClient(url = connection.relayURL, scope = nwcScope, forWallet = true)
            val subId = "nwc-${eventId.take(8)}"
            val filter = """{"kinds":[$RESPONSE_KIND],"authors":["${connection.pubkey}"],"#e":["$eventId"],"limit":1}"""
            val req = "[\"REQ\",\"$subId\",$filter]"
            val publish = "[\"EVENT\",$signedJson]"
            // Sending and finishing take turns, so nothing goes out once this has ended.
            val gate = Any()
            var due = true
            var sent = false
            // Set once the request went out again: an error reply then waits for a paid one ([ZeusWait.ERROR_HOLD_MS]).
            var resent = false
            var heldError: Job? = null

            fun end(result: () -> Result<NWCResponse>) = synchronized(gate) {
                if (completed.compareAndSet(false, true)) {
                    client.disconnect()
                    cont.resumeWith(result())
                    nwcScope.cancel()
                }
            }

            fun timeoutAfter(ms: Long): Job = nwcScope.launch {
                delay(ms)
                if (!completed.get()) warnTimeout(sent, client.connectionState.value)
                end { Result.failure(NWCTimeoutException(sent)) }
            }

            fun walletGone() = wallet != null && !wallet.holds(configStore.config.value)

            // Subscribe to responses, then send the request if it is due. False when the socket isn't open.
            fun send(): Boolean = synchronized(gate) {
                if (completed.get()) return true
                if (due && walletGone()) {
                    if (!sent) {
                        end { Result.failure(NWCWalletChangedException()) }
                        return true
                    }
                    // The first copy may still be paid: no second one, only its answer is waited for.
                    due = false
                }
                if (client.connectionState.value != WebSocketClient.ConnectionState.CONNECTED || !client.send(req)) return false
                if (due) {
                    if (!client.send(publish)) return false
                    due = false
                    resent = sent
                    sent = true
                }
                true
            }

            nwcScope.launch {
                client.messages.collect { msg ->
                    if (completed.get()) return@collect
                    try {
                        val parsed = json.parseToJsonElement(msg).jsonArray
                        val type = parsed[0].jsonPrimitive.contentOrNull

                        when (type) {
                            "EVENT" -> {
                                if (parsed.size < 3) return@collect
                                if (parsed[1].jsonPrimitive.contentOrNull != subId) return@collect
                                val respEvent = parsed[2].jsonObject
                                if (!isWalletReply(respEvent, connection.pubkey, eventId)) return@collect

                                val respContent = respEvent["content"]?.jsonPrimitive?.contentOrNull
                                    ?: return@collect

                                val decrypted = NIP04Service.decrypt(
                                    respContent, connection.pubkey, connection.secret
                                ) ?: return@collect

                                val response = json.decodeFromString<NWCResponse>(decrypted)
                                synchronized(gate) {
                                    if (resent && response.error != null && !response.hasPreimage) {
                                        // One copy refused says nothing about the other, which may be paying:
                                        // give the paid reply a moment, then it is unconfirmed, whatever the code.
                                        if (heldError == null) heldError = nwcScope.launch {
                                            delay(ZeusWait.ERROR_HOLD_MS)
                                            end { Result.failure(NWCNoPreimageException()) }
                                        }
                                    } else {
                                        heldError?.cancel()
                                        end { Result.success(response) }
                                    }
                                }
                            }
                        }
                    } catch (_: Exception) {}
                }
            }

            nwcScope.launch {
                combine(client.generation, client.connectionState) { opened, state -> opened to state }.collect { send() }
            }
            client.connect()

            var deadline = System.currentTimeMillis() + timeoutMs
            var timeout = timeoutAfter(timeoutMs)

            // Open Zeus: back in the app with no reply, the same signed event goes out again.
            if (zeusWait != null) nwcScope.launch {
                zeusWait.returns.collect {
                    delay(ZeusWait.RETURN_GRACE_MS)
                    // Disconnected since: no second copy; the wait goes on as it was.
                    if (completed.get() || (sent && walletGone())) return@collect
                    // At least [ZeusWait.AFTER_RESEND_MS] more for the answer, never less than was left.
                    val now = System.currentTimeMillis()
                    deadline = maxOf(deadline, now + ZeusWait.AFTER_RESEND_MS)
                    timeout.cancel()
                    timeout = timeoutAfter(deadline - now)
                    // The socket may have dropped while the app was away: it then goes out as the new one opens.
                    synchronized(gate) { due = true }
                    if (!send()) client.connect()
                    Log.i(TAG, "Zeus: request ${eventId.take(8)} goes out again after return")
                }
            }

            cont.invokeOnCancellation {
                synchronized(gate) { completed.set(true) }
                client.disconnect()
                nwcScope.cancel()
            }
        }
    }

    // ══════════════════════════════════════════════════════════════════
    // Helpers
    // ══════════════════════════════════════════════════════════════════

    private fun extractStringValue(element: JsonElement): String {
        return when (element) {
            is JsonPrimitive -> element.contentOrNull ?: ""
            else -> element.toString()
        }
    }

    private fun extractLongValue(element: JsonElement): Long {
        return when (element) {
            is JsonPrimitive -> {
                element.longOrNull ?: element.doubleOrNull?.toLong()
                ?: element.contentOrNull?.toLongOrNull() ?: 0L
            }
            else -> 0L
        }
    }
}

// ── Request/Response types ────────────────────────────────────────

@Serializable
data class NWCRequest(
    val method: String,
    val params: NWCParams? = null,
)

@Serializable
data class NWCParams(
    val invoice: String? = null,
    val amount: Long? = null,
    val description: String? = null,
    val expiry: Int? = null,
    /** NIP-47 pay_invoice metadata; `nostr` carries a zap's 9734 (Minibits keeps it on the payment). */
    val metadata: JsonObject? = null,
)

@Serializable
data class NWCResponse(
    val result_type: String? = null,
    val result: Map<String, JsonElement>? = null,
    val error: NIP47Error? = null,
) {
    val hasPreimage: Boolean
        get() = !(result?.get("preimage") as? JsonPrimitive)?.contentOrNull.isNullOrBlank()
}

@Serializable
data class NIP47Error(
    val code: String = "OTHER",
    val message: String = "",
)

open class NWCException(message: String) : Exception(message)

/**
 * Failed before the request was published: the wallet never saw it, so
 * nothing was paid.
 */
open class NWCNotSentException(message: String) : NWCException(message)

/**
 * The wallet answered pay_invoice with neither a preimage nor an error. It
 * may or may not have paid; it is never counted as paid.
 */
class NWCNoPreimageException : NWCException("The wallet didn't confirm the payment")

/**
 * No reply within the timeout. The request was already published ([sent]), so the
 * wallet may have acted on it — for pay_invoice, the payment may still settle.
 * Without a connection it wasn't, and never will be.
 */
class NWCTimeoutException(val sent: Boolean = true) : NWCException("Request timed out")

/**
 * A NIP-47 error the wallet answered with, keeping its code so callers can
 * tell "this wallet does not do that" from a real failure.
 */
class NWCWalletException(val code: String, message: String) : NWCException(message) {
    /** The wallet (or this connection's permissions) does not offer the method. */
    val isUnsupported: Boolean get() = code in setOf("NOT_IMPLEMENTED", "RESTRICTED", "UNAUTHORIZED")

    /**
     * The wallet refused before trying to pay (NIP-47 codes), so no money
     * moved. PAYMENT_FAILED, INTERNAL and OTHER are not here: a payment the
     * wallet tried may still settle.
     */
    val refusedBeforePaying: Boolean
        get() = code in setOf(
            "INSUFFICIENT_BALANCE", "QUOTA_EXCEEDED", "RATE_LIMITED",
            "RESTRICTED", "UNAUTHORIZED", "NOT_IMPLEMENTED",
        )
}
