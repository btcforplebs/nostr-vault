package com.nostrvault.data.audio

/**
 * Zap splits on a song (NIP-57 Appendix G): `["zap", <hex pubkey>, <relay>, <weight>]` tags name who a zap pays
 * instead of the author. Weights are summed and each gets its part; with no weights at all everyone gets the same; when
 * only some tags carry one, the rest get nothing. Music tab check 2026-12-07 fix 10. iOS: ZapSplits.swift.
 */
data class ZapSplit(val pubkey: String, val relay: String?, val weight: Double)

object ZapSplits {
    /** The largest weight read or written: far above any real split, and many of them still add up to a finite sum. */
    const val MAX_WEIGHT = 1_000_000_000.0

    private val HEX64 = Regex("^[0-9a-f]{64}$")

    /** The recipients [tags] name, one per pubkey (weights added), weight above 0 only. Empty: pay the author. */
    fun parse(tags: List<List<String>>): List<ZapSplit> {
        val raw = tags.filter { it.size >= 2 && it[0] == "zap" && HEX64.matches(it[1].trim().lowercase()) }
        if (raw.isEmpty()) return emptyList()
        val weights = raw.map { tag -> tag.getOrNull(3)?.trim()?.toDoubleOrNull()?.takeIf { it.isFinite() && it >= 0 && it <= MAX_WEIGHT } }
        val anyWeight = weights.any { it != null }
        val merged = LinkedHashMap<String, ZapSplit>()
        raw.forEachIndexed { i, tag ->
            val pubkey = tag[1].trim().lowercase()
            val weight = if (anyWeight) weights[i] ?: 0.0 else 1.0
            val relay = tag.getOrNull(2)?.trim()?.takeIf { it.startsWith("wss://") || it.startsWith("ws://") }
            val before = merged[pubkey]
            merged[pubkey] = if (before == null) ZapSplit(pubkey, relay, weight)
            else before.copy(relay = before.relay ?: relay, weight = before.weight + weight)
        }
        return merged.values.filter { it.weight > 0 }
    }

    /** One recipient's part of a zap. */
    data class Share(val pubkey: String, val relay: String?, val sats: Int, val percent: Double)

    /**
     * [totalSats] split over [splits] by weight, in whole sats (largest remainder: what rounding leaves goes one sat at a
     * time to the biggest leftovers, ties to the earlier tag), so the parts always add up to [totalSats].
     */
    fun shares(splits: List<ZapSplit>, totalSats: Int): List<Share> {
        val sum = splits.sumOf { it.weight }
        // A sum that overflowed to Infinity would make every part 0 sats and pay 1 each.
        if (splits.isEmpty() || !sum.isFinite() || sum <= 0 || totalSats <= 0) return emptyList()
        val exact = splits.map { totalSats * it.weight / sum }
        val sats = exact.map { kotlin.math.floor(it).toInt() }.toMutableList()
        var left = totalSats - sats.sum()
        val order = exact.indices.sortedWith(compareByDescending<Int> { exact[it] - sats[it] }.thenBy { it })
        for (i in order) { if (left <= 0) break; sats[i]++; left-- }
        return splits.mapIndexed { i, s -> Share(s.pubkey, s.relay, sats[i], 100.0 * s.weight / sum) }
    }

    /** The `zap` tags a song carries for [splits]; a weight is written as a whole number when it is one. */
    fun tags(splits: List<ZapSplit>, defaultRelay: String): List<List<String>> = splits.filter { it.weight > 0 }.map {
        val w = if (it.weight == kotlin.math.floor(it.weight)) it.weight.toLong().toString() else it.weight.toString()
        listOf("zap", it.pubkey, it.relay ?: defaultRelay, w)
    }

    /** A payee row in the publish form: who (npub or hex) and their weight, as typed. */
    data class DraftRow(val who: String = "", val weight: String = "1")

    /**
     * The splits the publish form's [rows] say, or the problem to show. A row with no key yet is ignored; each other row needs a
     * key ([decodeNpub] reads an npub) and a weight above 0. A key named twice adds its weights.
     */
    fun fromDraft(rows: List<DraftRow>, decodeNpub: (String) -> String?): Pair<List<ZapSplit>, String?> {
        val out = LinkedHashMap<String, Double>()
        for (row in rows) {
            val who = row.who.trim().removePrefix("nostr:")
            if (who.isEmpty()) continue   // a row not filled in yet
            val hex = when {
                who.startsWith("npub1", ignoreCase = true) -> decodeNpub(who.lowercase())
                HEX64.matches(who.lowercase()) -> who.lowercase()
                else -> null
            } ?: return emptyList<ZapSplit>() to "\"$who\" isn't an npub."
            val weight = row.weight.trim().toDoubleOrNull()?.takeIf { it.isFinite() && it > 0 && it <= MAX_WEIGHT }
                ?: return emptyList<ZapSplit>() to "Each payee needs a weight above 0."
            out[hex] = (out[hex] ?: 0.0) + weight
        }
        return out.map { (k, w) -> ZapSplit(k, null, w) } to null
    }

    /** "60%" or "33.3%". */
    fun percentLabel(percent: Double): String {
        val rounded = Math.round(percent * 10) / 10.0
        return if (rounded == kotlin.math.floor(rounded)) "${rounded.toLong()}%" else "$rounded%"
    }
}
