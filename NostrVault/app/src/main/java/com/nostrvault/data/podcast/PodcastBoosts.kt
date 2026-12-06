package com.nostrvault.data.podcast

import com.nostrvault.data.model.WebGate
import com.nostrvault.data.model.groups.Bech32Tlv
import com.nostrvault.util.Bolt11
import com.nostrvault.util.ZapAmount
import com.nostrvault.util.findAllOnce
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull

/**
 * "Boosted by people you follow" (RESEARCH/NV_PODCAST_BOOSTED_BY_FOLLOWS_2026_12_06.md §4):
 * the episodes and shows your follows boosted, from Nostr alone. Pure, so JVM tests load it.
 *
 * A boost is a NIP-57 zap receipt (kind 9735) with NIP-73 `i`/`k` tags. Fountain's
 * LNURL server signs it, the uppercase `P` names the booster, and `description`
 * holds the booster's signed 9734. The booster also posts a kind 1 with the same
 * `i` tags, their message and a `nostr:nevent` pointing at the receipt. Apps like
 * Hopp post only the kind 1. So:
 * - a receipt counts only when its 9734 checks out (signature, same payee, `P` ==
 *   signer, amount == invoice) and every podcast ID on the receipt is in that
 *   request. `P` alone is the LNURL server's claim, and some relays ignore `#P`
 *   filters, so it is checked again here;
 * - a kind 1 that points at a counted receipt only adds its message. One with no
 *   receipt counts as a boost with no sats;
 * - only people you follow count, and only while the gate lets them in (blocks apply);
 * - boost-bot notes are already gone ([PodcastSpamFilter] at ingest). A bot
 *   client's receipt is still a real payment by a follow, so it counts (plan §5.2).
 *
 * Web twin: web-vault readers/podcasts/podcast-boosts.js.
 */
object PodcastBoosts {
    const val RECEIPT_KIND = PodcastDiscoveryKind.RECEIPT
    /** How far back the row looks (plan §5.3: 30 days keeps it "what's hot with my people"). */
    const val WINDOW_S = 30L * 86_400

    private val json = Json { ignoreUnknownKeys = true }
    private val HEX64 = Regex("^[0-9a-f]{64}$")
    private val REF = Regex("nostr:((?:nevent|note)1[02-9ac-hj-np-z]+)", RegexOption.IGNORE_CASE)

    /** One verified boost: a receipt, or a kind 1 with no receipt (no sats). */
    data class Boost(
        val id: String,
        val booster: String,
        val sats: Long,
        val at: Long,
        val ids: List<Pair<PodcastId, String?>>,
        val message: String,
    )

    /**
     * One receipt as a boost, or null unless it holds up. [verify] checks the
     * 9734's id and signature (event JSON text in; once per event via VerifiedEvents).
     */
    fun receipt(e: PodcastDiscoveryEvent, verify: (String) -> Boolean = { com.nostrvault.relay.VerifiedEvents.verify(it) }): Boost? {
        if (e.kind != RECEIPT_KIND) return null
        val named = e.value("P")?.lowercase() ?: return null
        if (!HEX64.matches(named)) return null
        val req = request(e, verify) ?: return null
        if (req.pubkey != named) return null
        val ids = PodcastId.allInTags(e.tags)
        val asked = PodcastId.allInTags(req.tags).map { it.first }.toSet()
        if (ids.isEmpty() || ids.any { PodcastSpamFilter.isFakeGuid(it.first.guid) || it.first !in asked }) return null
        return Boost(e.id, named, ZapAmount.sats(e.tags), req.createdAt.takeIf { it > 0 } ?: e.createdAt, ids, clean(req.content))
    }

    private class Request(val pubkey: String, val createdAt: Long, val tags: List<List<String>>, val content: String)

    /** The receipt's 9734, only when it is signed, names the same payee, and asked for what the invoice charges. */
    private fun request(e: PodcastDiscoveryEvent, verify: (String) -> Boolean): Request? {
        val text = e.value("description") ?: return null
        val obj = runCatching { json.parseToJsonElement(text) as? JsonObject }.getOrNull() ?: return null
        if ((obj["kind"] as? JsonPrimitive)?.intOrNull != 9734) return null
        val pubkey = (obj["pubkey"] as? JsonPrimitive)?.contentOrNull?.lowercase() ?: return null
        if (!HEX64.matches(pubkey)) return null
        val tags = (obj["tags"] as? JsonArray)?.map { t ->
            (t as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.contentOrNull }.orEmpty()
        } ?: return null
        if (!runCatching { verify(obj.toString()) }.getOrDefault(false)) return null
        fun tag(list: List<List<String>>, name: String) = list.firstOrNull { it.size >= 2 && it[0] == name }?.get(1)
        val payee = tag(e.tags, "p") ?: return null
        if (tag(tags, "p") != payee) return null
        val askedMsat = tag(tags, "amount")?.toLongOrNull()
        val charged = tag(e.tags, "bolt11")?.let(Bolt11::msat)
        if (askedMsat != null && charged != null && askedMsat / 1000 != charged / 1000) return null
        val at = (obj["created_at"] as? JsonPrimitive)?.contentOrNull?.toLongOrNull() ?: 0L
        return Request(pubkey, at, tags, (obj["content"] as? JsonPrimitive)?.contentOrNull ?: "")
    }

    /** The event ids a note's text points at with nostr:nevent / nostr:note. */
    fun referencedIds(content: String): List<String> = REF.findAllOnce(content).mapNotNull { m ->
        val ref = m.groupValues[1].lowercase()
        val hrp = ref.substringBefore('1')
        val data = Bech32Tlv.decode(ref, hrp) ?: return@mapNotNull null
        val id = when (hrp) {
            "note" -> data.takeIf { it.size == 32 }
            else -> tlvId(data)
        } ?: return@mapNotNull null
        id.joinToString("") { "%02x".format(it) }
    }.toList()

    /** The TLV 0 (special) entry of an nevent: the 32-byte event id. */
    private fun tlvId(data: ByteArray): ByteArray? {
        var i = 0
        while (i + 2 <= data.size) {
            val type = data[i].toInt() and 0xff
            val len = data[i + 1].toInt() and 0xff
            if (i + 2 + len > data.size) return null
            if (type == 0) return if (len == 32) data.copyOfRange(i + 2, i + 2 + len) else null
            i += 2 + len
        }
        return null
    }

    /** A boost message as words: links and nostr: references taken out. */
    fun clean(text: String): String = text
        .replace(Regex("nostr:[a-z0-9]+", RegexOption.IGNORE_CASE), " ")
        .replace(Regex("https?://\\S+", RegexOption.IGNORE_CASE), " ")
        .replace(Regex("\\s+"), " ")
        .trim()

    /**
     * The row's items, most boosters first, then most sats, then newest.
     * [receipts]: kind 9735; [notes]: kind 1 already past the bot filter; [follows]: hex keys.
     */
    fun rows(
        receipts: Collection<PodcastDiscoveryEvent>,
        notes: Collection<PodcastDiscoveryEvent>,
        follows: Set<String>,
        gate: PodcastGate,
        now: Long = System.currentTimeMillis() / 1000,
        windowS: Long = WINDOW_S,
        verify: (String) -> Boolean = { com.nostrvault.relay.VerifiedEvents.verify(it) },
    ): List<PodcastBoostRow> {
        val followSet = follows.mapTo(HashSet()) { it.lowercase() }
        val since = now - windowS
        val memo = HashMap<String, Boolean>()
        fun counts(person: String) = memo.getOrPut(person) {
            person in followSet && !gate.isBlocked(person) &&
                WebGate.judge(person, gate.web) == WebGate.Verdict.INSIDE
        }
        val boosts = mutableListOf<Boost>()
        val byReceipt = HashMap<String, Boost>()
        val messageOf = HashMap<String, String>()
        for (e in receipts) {
            if (e.id in byReceipt) continue
            val b = receipt(e, verify) ?: continue
            if (b.at < since || !counts(b.booster)) continue
            byReceipt[b.id] = b
            boosts += b
        }
        for (e in notes) {
            val by = e.pubkey.lowercase()
            if (e.kind != PodcastDiscoveryKind.NOTE || e.createdAt < since || !counts(by)) continue
            val ids = PodcastId.allInTags(e.tags)
            if (ids.isEmpty() || ids.any { PodcastSpamFilter.isFakeGuid(it.first.guid) }) continue
            val message = clean(e.content)
            val paid = referencedIds(e.content).mapNotNull { byReceipt[it] }.firstOrNull { it.booster == by }
            if (paid != null) {
                if (paid.message.isEmpty() && paid.id !in messageOf) messageOf[paid.id] = message
                continue
            }
            boosts += Boost(e.id, by, 0, e.createdAt, ids, message)
        }

        val rows = LinkedHashMap<String, PodcastBoostRow>()
        for (b in boosts.sortedByDescending { it.at }) {
            val show = b.ids.firstOrNull { it.first is PodcastId.Show }
            val main = b.ids.firstOrNull { it.first is PodcastId.Episode } ?: show ?: continue
            val key = main.first.value
            var row = rows[key] ?: PodcastBoostRow(main.first)
            if (row.showId == null && show != null && show.first != main.first) row = row.copy(showId = show.first)
            if (row.hint == null && main.second != null) row = row.copy(hint = main.second)
            val message = b.message.ifEmpty { messageOf[b.id] ?: "" }
            row = row.copy(
                boosters = if (b.booster in row.boosters) row.boosters else row.boosters + b.booster,
                sats = row.sats + b.sats,
                latest = maxOf(row.latest, b.at),
                messages = if (message.isEmpty() || row.messages.any { it.pubkey == b.booster && it.text == message }) row.messages
                else row.messages + PodcastBoostMessage(b.booster, message),
            )
            rows[key] = row
        }
        return rows.values.sortedWith(
            compareByDescending<PodcastBoostRow> { it.boosters.size }
                .thenByDescending { it.sats }
                .thenByDescending { it.latest },
        )
    }

    /** "Boosted by Henrik", or "Boosted by Henrik + 2" with several. [nameOf] gives a display name or null. */
    fun line(boosters: List<String>, nameOf: (String) -> String?): String {
        val first = boosters.firstOrNull() ?: return ""
        val name = nameOf(first)?.takeIf { it.isNotBlank() } ?: "someone"
        return if (boosters.size > 1) "Boosted by $name + ${boosters.size - 1}" else "Boosted by $name"
    }
}

/** One boosted episode (or show) and who boosted it. [boosters] newest first. */
data class PodcastBoostRow(
    val podcastId: PodcastId,
    val showId: PodcastId? = null,
    /** A web page for it from the `i` tag (usually fountain.fm); opened only on tap. */
    val hint: String? = null,
    val boosters: List<String> = emptyList(),
    val sats: Long = 0,
    val latest: Long = 0,
    val messages: List<PodcastBoostMessage> = emptyList(),
) {
    val key: String get() = podcastId.value
}

data class PodcastBoostMessage(val pubkey: String, val text: String)
