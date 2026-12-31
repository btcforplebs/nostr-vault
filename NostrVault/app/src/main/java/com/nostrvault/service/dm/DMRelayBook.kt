package com.nostrvault.service

import com.nostrvault.data.model.SavedDMRelays
import kotlinx.coroutines.flow.MutableStateFlow

/**
 * The only writer of [NostrService.dmRelayLists]: whose message relays (kind 10050) are known, how old each list is and
 * when relays were last asked for it (issue 4529). The newest list by its own date wins, wherever it comes from, so an
 * old copy on an index never replaces a newer one. Rules: PLANS/NV_DM_RELAY_REFRESH_2026_12_31.md.
 */
internal class DMRelayBook(private val lists: MutableStateFlow<Map<String, List<String>>>) {
    /** A list found somewhere; [at] is its own date, null when whoever had it couldn't say. */
    class Found(val relays: List<String>, val at: Long?)

    private data class Dates(val at: Long? = null, val checked: Long? = null, val before: List<String> = emptyList())

    private val dates = HashMap<String, Dates>()

    fun offer(pubkey: String, relays: List<String>, at: Long) = offer(mapOf(pubkey to Found(relays, at)))

    /** Takes each list that isn't older than the one held. One without relays, or dated ahead, says nothing. */
    @Synchronized
    fun offer(found: Map<String, Found>) {
        val held = lists.value
        val put = HashMap<String, List<String>>()
        for ((pubkey, new) in found) {
            if (new.relays.isEmpty() || new.at?.let { ListMerge.notAhead(it) } == false) continue
            val now = dates[pubkey] ?: Dates()
            if (now.at != null && (new.at == null || new.at < now.at)) continue
            val have = held[pubkey]
            val before = when {
                have == new.relays -> now.before
                now.at == null -> have.orEmpty()
                // Found by the way, no lookup since: the relays that worked so far still count.
                now.checked == null -> now.before
                else -> emptyList()
            }
            dates[pubkey] = now.copy(at = new.at, before = before)
            if (have != new.relays) put[pubkey] = new.relays
        }
        if (put.isNotEmpty()) lists.value = held + put
    }

    /** Relays were asked for [pubkey]'s 10050 at [now] and at least one answered. Nothing else counts as a check. */
    @Synchronized
    fun markChecked(pubkey: String, now: Long) {
        dates[pubkey] = (dates[pubkey] ?: Dates()).copy(checked = now)
    }

    /** Whether [pubkey]'s list was last checked over [MAX_AGE_SECONDS] ago, or never. */
    @Synchronized
    fun needsCheck(pubkey: String, now: Long): Boolean {
        val checked = dates[pubkey]?.checked ?: return true
        return now - checked !in 0 until MAX_AGE_SECONDS
    }

    /** The relays of a list without a date that the one held now replaced. */
    @Synchronized
    fun before(pubkey: String): List<String> = dates[pubkey]?.before.orEmpty()

    /** Adds what was saved; a list that came in meanwhile stays, unless the saved one is newer. */
    @Synchronized
    fun load(saved: Map<String, SavedDMRelays>) {
        val live = lists.value
        val out = HashMap(live)
        for ((pubkey, s) in saved) {
            if (s.relays.isEmpty()) continue
            val now = dates[pubkey] ?: Dates()
            val have = live[pubkey]
            val checked = listOfNotNull(now.checked, s.checked).maxOrNull()
            dates[pubkey] = when {
                have == null || (s.at != null && (now.at == null || now.at < s.at)) -> {
                    out[pubkey] = s.relays
                    Dates(s.at, checked, s.before)
                }
                have == s.relays -> now.copy(checked = checked, before = s.before)
                s.at == null -> now.copy(checked = checked, before = s.relays)
                else -> now.copy(checked = checked)
            }
        }
        if (out != live) lists.value = out
    }

    @Synchronized
    fun snapshot(): Map<String, SavedDMRelays> = lists.value.mapValues { (pubkey, relays) ->
        val d = dates[pubkey] ?: Dates()
        SavedDMRelays(relays, d.at, d.checked, d.before)
    }

    companion object {
        /** A list checked within this is used at once. */
        const val MAX_AGE_SECONDS = 24 * 3_600L
    }
}
