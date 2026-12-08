package com.nostrvault.data.model.groups

import com.nostrvault.data.model.TrustGate

/**
 * Which faces a group chat's "In voice" and "Active recently" strips may draw
 * (Logen's voice-room go: hide faces of people outside your web). Someone
 * outside your web, or blocked, gets the group's picture, never their own:
 * its host would learn your IP as soon as the chat opens. The same rule as
 * the voice room grid and the folded voice circle. Apple twin:
 * GroupPresenceStrip.face(_:) (#3307).
 */
object GroupPresenceFaces {

    /**
     * Yours, any of your accounts, or someone in your web who isn't blocked.
     * An empty [trusted] means the web hasn't loaded, so it fails closed, as
     * the chat fold does ([GroupWebFold]).
     */
    fun showsFace(pubkey: String, trusted: Set<String>, blocked: Set<String>, own: Set<String>): Boolean {
        val pk = pubkey.lowercase()
        if (pk in own) return true
        if (pk in blocked) return false
        return TrustGate.allows(pk, trusted, own)
    }

    /** What a strip draws for one person. */
    sealed interface Face {
        /** Their own avatar (picture from the profile cache). */
        data class Own(val pubkey: String) : Face
        /** The group's picture: outside your web, blocked, or the web not loaded yet. */
        data object Group : Face
    }

    /** The faces for [pubkeys], in order, capped at [max]. */
    fun faces(
        pubkeys: List<String>,
        trusted: Set<String>,
        blocked: Set<String>,
        own: Set<String>,
        max: Int = MAX_FACES,
    ): List<Face> = pubkeys.take(max).map { pk ->
        if (showsFace(pk, trusted, blocked, own)) Face.Own(pk) else Face.Group
    }

    const val MAX_FACES = 3
}
