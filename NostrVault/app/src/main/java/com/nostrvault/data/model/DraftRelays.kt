package com.nostrvault.data.model

/**
 * The relays a note is meant for, when it was started from the Relays feed
 * ("Posting only to…"), carried by its draft. Without it a draft of such a
 * note came back as an ordinary one and went to every relay.
 * iOS: DraftRelays.swift, same tag and rules.
 */
object DraftRelays {
    /** Among the draft's inner tags, sealed with its text ([DraftEvents.seal]); never on the note itself. */
    const val TAG = "nv-only-relays"

    fun tags(relays: List<String>?): List<List<String>> = relays?.let { listOf(listOf(TAG) + it) } ?: emptyList()

    /** Null: an ordinary draft. Empty: no relay picked, which is still never "everywhere". */
    fun read(tags: List<List<String>>): List<String>? = tags.firstOrNull { it.firstOrNull() == TAG }?.drop(1)

    /** The draft's relays. A copy an older version of this app fetched has them only in its tags. */
    fun of(draft: Draft): List<String>? = draft.targetRelays ?: read(draft.tags)

    /**
     * The newer of two copies wins, but a copy saved by an app that doesn't
     * know about this never widens who the note is for.
     */
    fun merged(newer: List<String>?, older: List<String>?): List<String>? = newer ?: older

    /**
     * What a composer posts to: the opened draft's relays, else its own. An
     * ordinary draft picked in a Relays-feed composer stays on that
     * composer's relays, as the line above the editor says.
     */
    fun effective(draft: List<String>?, composer: List<String>?): List<String>? = draft ?: composer
}
