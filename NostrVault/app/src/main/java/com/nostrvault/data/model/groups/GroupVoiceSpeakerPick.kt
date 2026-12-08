package com.nostrvault.data.model.groups

import com.nostrvault.data.model.TrustGate

/**
 * Whose face the folded bar's voice circle shows (Logen d1197bff, go
 * c6cc3969): whoever is talking, or the group picture when nobody is, with
 * no flicker on quick swaps. Pure: the caller passes the clock and the last
 * result, and wakes up again at [deadline]. The numbers are the web
 * helper's (`net/voice-minimise.js` speakerPick) and Apple's
 * (`GroupVoiceSpeakerPick.swift`), so all three switch at the same moments.
 * RESEARCH/NV_VOICE_ROOM_WHO_BEFORE_JOIN_2026_12_08.md section 6.
 *
 * - Sticky: the shown person stays while they talk, even if someone louder starts.
 * - A new face stays at least [DWELL_MS].
 * - The shown person quiet and someone else talking: switch after [HANDOVER_MS]
 *   of quiet (LiveKit's flag drops on breaths between words).
 * - Nobody talking: keep the last face [HOLD_MS], then the group picture.
 * - You are never shown: only you talking is the group picture.
 * - Someone who left the room is dropped at once.
 * - Someone outside your web (or blocked) is never picked, so their picture
 *   host never learns you're listening ([showsFace]).
 */
object GroupVoiceSpeakerPick {
    const val DWELL_MS = 1_500L
    const val HANDOVER_MS = 600L
    const val HOLD_MS = 2_000L
    /** The circle's crossfade between faces. */
    const val FADE_MS = 200

    /** [shown] null: the group picture. [quietSince]: when [shown] stopped talking. */
    data class Pick(val shown: String? = null, val since: Long = 0L, val quietSince: Long? = null)

    val NONE = Pick()

    /**
     * The next pick. [speaking]: who talks now, loudest first (LiveKit's
     * activeSpeakers). [present]: everyone in the room. Keys are compared lowercase.
     */
    fun next(speaking: List<String>, present: Set<String>, me: String?, now: Long, last: Pick, shows: (String) -> Boolean = { true }): Pick {
        val self = me?.lowercase()
        val here = present.mapTo(HashSet()) { it.lowercase() }
        val candidates = candidates(speaking, present, me, shows)
        val shown = last.shown?.lowercase()?.takeIf { it in here && it != self && shows(it) }
            ?: return candidates.firstOrNull()?.let { Pick(it, now, null) } ?: NONE
        if (shown in candidates) return Pick(shown, last.since, null)
        val quiet = last.quietSince ?: now
        val dwelt = now - last.since >= DWELL_MS
        val other = candidates.firstOrNull()
        return when {
            other != null && dwelt && now - quiet >= HANDOVER_MS -> Pick(other, now, null)
            other == null && dwelt && now - quiet >= HOLD_MS -> NONE
            else -> Pick(shown, last.since, quiet)
        }
    }

    /** Who may be shown now, loudest first: talking, still here, not you, and passing [shows]. */
    fun candidates(speaking: List<String>, present: Set<String>, me: String?, shows: (String) -> Boolean = { true }): List<String> {
        val self = me?.lowercase()
        val here = present.mapTo(HashSet()) { it.lowercase() }
        return speaking.map { it.lowercase() }.filter { it != self && it in here && shows(it) }.distinct()
    }

    /** When [pick] can change with no new speaker event; null while nothing is pending. */
    fun deadline(pick: Pick, othersTalking: Boolean): Long? {
        if (pick.shown == null) return null
        val quiet = pick.quietSince ?: return null
        return maxOf(pick.since + DWELL_MS, quiet + if (othersTalking) HANDOVER_MS else HOLD_MS)
    }

    /**
     * A face may show: yours, any of your accounts, or someone in your web who
     * isn't blocked. An empty [trusted] means the web hasn't loaded, so it
     * fails closed, the same rule as the group chat fold ([GroupWebFold]).
     */
    fun showsFace(pubkey: String, trusted: Set<String>, blocked: Set<String>, own: Set<String>): Boolean {
        val pk = pubkey.lowercase()
        if (pk in own) return true
        if (pk in blocked) return false
        return TrustGate.allows(pk, trusted, own)
    }
}
