package com.nostrvault.service

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.DashboardEvent
import com.nostrvault.data.model.FeedDashboardSnapshot
import com.nostrvault.data.model.ZapDay
import com.nostrvault.relay.HavenBridge
import com.nostrvault.util.WalletTransaction
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import javax.inject.Inject
import javax.inject.Singleton

/**
 * Finds the dashboard's zaps of the last 24 hours ([ZapDay]). Receipts are
 * anyone's events: one counts only when the zapped person's own zap service
 * published it and the request inside checks out. Zaps you sent also come
 * from this phone's log and, a little later, from the wallet's history.
 * Reads only: nothing here pays, signs or publishes.
 */
@Singleton
class ZapDayLoader internal constructor(
    private val nostrService: NostrService,
    private val configStore: ConfigStore,
    private val nwcService: NWCService,
    private val sentZaps: SentZapLog,
    /** Whether a raw event's id and signature check out. A test hands in its own. */
    private val verify: (String) -> Boolean,
    /** Who may publish receipts for a person. A test hands in its own. */
    private val publisherOf: suspend (pubkey: String) -> ZapValidationService.Publisher,
    /** Whether the account has an NWC wallet: WalletStatus's answer. A test hands in its own. */
    private val hasNWC: () -> Boolean,
) {
    @Inject constructor(
        nostrService: NostrService,
        configStore: ConfigStore,
        nwcService: NWCService,
        sentZaps: SentZapLog,
        walletStatus: WalletStatus,
    ) : this(
        nostrService, configStore, nwcService, sentZaps,
        verify = HavenBridge::verifyEvent,
        publisherOf = { ZapValidationService.publisherOf(it, nostrService.profiles.value) },
        hasNWC = { walletStatus.current().hasNWC },
    )

    /** What the relays and this phone's log say, kept so the wallet's history can be added ([withWallet]). */
    class Found internal constructor(
        val day: ZapDay,
        internal val me: String,
        internal val since: Long,
        internal val log: List<ZapDay.Logged>,
        internal val receipts: List<ZapDay.Receipt>,
    )

    private class Asked(val events: List<DashboardEvent>, val answered: Boolean)

    /** Goes up when a zap was sent since the last look. */
    val version: Int get() = sentZaps.version

    suspend fun load(me: String, since: Long): Found = coroutineScope {
        if (me.isEmpty()) return@coroutineScope Found(ZapDay(), me, since, emptyList(), emptyList())
        val config = configStore.config.value
        // Zaps to you land in the vault's inbox, not at its main address.
        val vault = listOfNotNull(config.nostrURL, config.localInboxURL).distinct()
        val outside = config.readRelays.filter { it !in vault }.distinct()
        // Receipts of zaps you sent go to the relays the zap named: your published inbox is one of them.
        val sentRelays = (outside + nostrService.relayLists.value[me].orEmpty()).distinctBy { it.lowercase().trimEnd('/') }.take(MAX_RELAYS)

        val log = async { sentZaps.sent(me, since) }
        val toMe = async { ask("#p", me, since, (vault + outside).take(MAX_RELAYS)) }
        // The vault keeps what is sent to you, so its word alone is not an answer about zaps you sent.
        val byMe = async { ask("#P", me, since, sentRelays) }
        val byMeInVault = async { ask("#P", me, since, vault) }

        val toYou = async {
            val asked = toMe.await()
            val found = read(asked.events).filter { it.recipient == me }
            when {
                !asked.answered -> null
                found.isEmpty() -> emptyList()
                else -> when (val mine = withTimeoutOrNull(TRUST_MS) { publisher(me) } ?: ZapValidationService.Publisher.Unreachable) {
                    is ZapValidationService.Publisher.Known -> ZapDay.toYou(found.filter { mine.isFrom(it) }, me, since)
                    ZapValidationService.Publisher.None -> emptyList()
                    // Receipts are there, but nobody can say yet whether they are real.
                    ZapValidationService.Publisher.Unreachable -> null
                }
            }
        }
        val outsideAnswer = byMe.await()
        val vaultAnswer = byMeInVault.await()
        val sent = trusted(read((outsideAnswer.events + vaultAnswer.events).distinctBy { it.id }).filter { it.request.senderPubkey == me })
        val answered = outsideAnswer.answered || (sentRelays.isEmpty() && vaultAnswer.answered)
        val rows = ZapDay.sent(log.await(), sent, emptyList(), me, since, verify)
        Found(ZapDay(toYou.await(), rows.takeIf { answered || it.isNotEmpty() }), me, since, log.await(), sent)
    }

    /**
     * [found] with the zaps the wallet's history knows, or null when it can't add any. A sleeping phone wallet can
     * take 15 s, so the card is drawn without waiting for this.
     */
    suspend fun withWallet(found: Found): ZapDay? {
        if (found.me.isEmpty() || !hasNWC()) return null
        val history = history(found.since) ?: return null
        val rows = withContext(Dispatchers.Default) { ZapDay.sent(found.log, found.receipts, history, found.me, found.since, verify) }
        return found.day.copy(sent = rows).takeIf { it != found.day }
    }

    /** The wallet's payments back to [since], or null when it didn't answer or doesn't share them. */
    private suspend fun history(since: Long): List<WalletTransaction>? {
        val all = ArrayList<WalletTransaction>()
        for (page in 0 until WALLET_PAGES) {
            val rows = try {
                nwcService.listTransactions(limit = WALLET_PAGE_SIZE, offset = page * WALLET_PAGE_SIZE)
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                return all.takeIf { page > 0 }
            }
            all += rows
            if (rows.size < WALLET_PAGE_SIZE || rows.last().createdAt < since) break
        }
        return all
    }

    private suspend fun ask(tag: String, me: String, since: Long, relays: List<String>): Asked {
        if (relays.isEmpty()) return Asked(emptyList(), false)
        val filter = """{"kinds":[${FeedDashboardSnapshot.ZAP_RECEIPT_KIND}],"$tag":["$me"],"since":$since,"limit":$LIMIT}"""
        var answered = false
        val raw = nostrService.queryRawEvents(listOf(filter), relays, timeoutMs = QUERY_MS, onAnswered = { answered = true })
        val events = withContext(Dispatchers.Default) { raw.filter { verify(it.toString()) }.mapNotNull(DashboardEvent::from) }
        return Asked(events, answered || raw.isNotEmpty())
    }

    private suspend fun read(events: List<DashboardEvent>): List<ZapDay.Receipt> =
        withContext(Dispatchers.Default) { events.mapNotNull { ZapDay.Receipt.of(it, verify) } }

    /** Those of [receipts] published by the zapped person's own zap service. */
    private suspend fun trusted(receipts: List<ZapDay.Receipt>): List<ZapDay.Receipt> = coroutineScope {
        val people = receipts.map { it.recipient }.distinct()
        if (people.isEmpty()) return@coroutineScope emptyList()
        val unknown = people.filter { it !in nostrService.profiles.value }
        if (unknown.isNotEmpty()) {
            nostrService.fetchMissingProfiles(unknown)
            withTimeoutOrNull(TRUST_MS) { nostrService.profiles.first { held -> unknown.all { it in held } } }
        }
        val gate = Semaphore(LOOKUPS_AT_ONCE)
        val known = people.map { p -> async { p to gate.withPermit { withTimeoutOrNull(TRUST_MS) { publisherOf(p) } } } }.awaitAll().toMap()
        receipts.filter { (known[it.recipient] as? ZapValidationService.Publisher.Known)?.isFrom(it) == true }
    }

    private suspend fun publisher(me: String): ZapValidationService.Publisher {
        if (me !in nostrService.profiles.value) nostrService.refreshAuthorProfile(me)
        return publisherOf(me)
    }

    private fun ZapValidationService.Publisher.Known.isFrom(receipt: ZapDay.Receipt) = pubkey.equals(receipt.publisher, ignoreCase = true)

    private companion object {
        const val LIMIT = 500
        const val MAX_RELAYS = 6
        const val QUERY_MS = 8_000L
        const val TRUST_MS = 4_000L
        const val LOOKUPS_AT_ONCE = 8
        const val WALLET_PAGE_SIZE = 50
        const val WALLET_PAGES = 4
    }
}
