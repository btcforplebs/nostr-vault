package com.nostrvault.service.audio

import com.nostrvault.data.podcast.PodcastValueRecipient

/**
 * Who streaming sats and boosts pay (F4 design §4b, Tron M1). Pure.
 * - RSS show: the episode's `podcast:value` recipients (lightning addresses; `node` recipients are kept so the
 *   screen can say they were skipped).
 * - NIP-F4 show: the `lud16` of each **verified** host (their own 10064/10164 lists the show, R0), split evenly.
 *   Never the show key's own kind 0: a leaked show key could edit it and take every payment while the badge still
 *   shows.
 * - Song (36787): its author's `lud16`.
 * Apple twin `Models/Audio/ValueRecipients.swift`.
 */
object ValueRecipients {
    fun forFeed(value: List<PodcastValueRecipient>): List<ValueStreamLedger.Recipient> = value.map {
        ValueStreamLedger.Recipient(name = it.name, address = it.address, split = it.split, isFee = it.isFee, type = it.type)
    }

    /** [lud16] maps a pubkey to the lightning address in its own kind 0. */
    fun forNostrShow(show: String, verifiedHosts: List<String>, lud16: Map<String, String>): List<ValueStreamLedger.Recipient> {
        val showKey = show.lowercase()
        val seen = HashSet<String>()
        return verifiedHosts.mapNotNull { raw ->
            val host = raw.lowercase()
            if (host == showKey || !seen.add(host)) return@mapNotNull null
            val address = lud16[host]?.takeIf { it.contains("@") } ?: return@mapNotNull null
            ValueStreamLedger.Recipient(address = address, split = 1, pubkey = host)
        }
    }

    fun forSong(authorLud16: String?, author: String? = null): List<ValueStreamLedger.Recipient> {
        val a = authorLud16?.takeIf { it.contains("@") } ?: return emptyList()
        return listOf(ValueStreamLedger.Recipient(address = a, split = 1, pubkey = author))
    }

    /** "2 of 3 recipients can be paid; Alice's node needs keysend." */
    fun skippedLine(recipients: List<ValueStreamLedger.Recipient>): String? {
        val skipped = recipients.filter { !it.payable && !it.isFee }
        if (skipped.isEmpty()) return null
        val payable = recipients.count { it.payable && !it.isFee }
        val total = recipients.count { !it.isFee }
        val names = skipped.joinToString(", ") { it.name ?: "One recipient" }
        return "$payable of $total recipients can be paid; $names needs keysend."
    }
}
