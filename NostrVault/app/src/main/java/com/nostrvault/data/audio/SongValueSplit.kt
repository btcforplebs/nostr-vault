package com.nostrvault.data.audio

/**
 * A song's own split for boosts and streaming sats: its NIP-57 `["zap", <pubkey>, <relay>, <weight>]` tags, read
 * strictly because sats are sent without asking again. One tag that can't be read makes the whole split unusable, and
 * the song's author is paid as before; nobody's part is ever guessed or handed to the others. Pure.
 * Apple twin `Models/Audio/SongValueSplit.swift`; both pass `song-split-cases.json`.
 */
object SongValueSplit {
    data class Payee(val pubkey: String, val weight: Int)

    /** The largest weight kept, once the weights are in lowest terms. */
    private const val MAX_WEIGHT = 1_000_000_000L

    private val HEX64 = Regex("[0-9a-f]{64}")

    /** Up to 9 digits, then up to 6 decimals. */
    private val WEIGHT = Regex("([0-9]{1,9})(?:\\.([0-9]{1,6}))?")

    /**
     * Who [tags] pay, in tag order, one per pubkey (a repeat adds its weight), or null when there is no split to follow:
     * no zap tag, one that can't be read, or nobody with a weight. With no weights at all everyone gets the same; when
     * only some tags have one, the rest get nothing.
     */
    fun payees(tags: List<List<String>>): List<Payee>? {
        val read = tags.filter { it.firstOrNull() == "zap" }.map { tag ->
            val pubkey = tag.getOrNull(1)?.trim(::blank)?.lowercase()?.takeIf(HEX64::matches) ?: return null
            val raw = tag.getOrNull(3)?.trim(::blank).orEmpty()
            pubkey to if (raw.isEmpty()) null else millionths(raw) ?: return null
        }
        val weighted = read.any { it.second != null }
        val sums = LinkedHashMap<String, Long>()
        for ((pubkey, own) in read) {
            val weight = if (weighted) own ?: 0L else 1L
            if (weight > 0) sums[pubkey] = (sums[pubkey] ?: 0L) + weight
        }
        val divisor = sums.values.fold(0L, ::gcd)
        if (divisor <= 0) return null
        if (sums.values.any { it / divisor > MAX_WEIGHT }) return null
        return sums.map { (pubkey, sum) -> Payee(pubkey, (sum / divisor).toInt()) }
    }

    /** What may stand around a pubkey or weight; the same few on iPhone and Mac. */
    private fun blank(c: Char): Boolean = c in " \t\r\n"

    /** "2" or "33.3333" in millionths; null for anything else. */
    private fun millionths(raw: String): Long? {
        val (whole, decimals) = WEIGHT.matchEntire(raw)?.destructured ?: return null
        return (whole + decimals.padEnd(6, '0')).toLong()
    }

    private tailrec fun gcd(a: Long, b: Long): Long = if (b == 0L) a else gcd(b, a % b)
}
