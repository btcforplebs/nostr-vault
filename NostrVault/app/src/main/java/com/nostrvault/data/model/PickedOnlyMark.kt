package com.nostrvault.data.model

/**
 * The mark on a post that goes only to picked relays (the Groups and Relays
 * feeds, "Posting only to…"). A Vault that finds the post on a picked relay,
 * or is one of them, keeps it and sends it nowhere: without the mark its sync
 * with your other relays uploaded it there (haven-go `picked_only.go`).
 *
 * It is on the post itself, so your Vault on every device knows it, whichever
 * way the post arrives. Anyone who can read the post can see the mark; it
 * names no relays ([DraftRelays] does, sealed). iOS twin: PickedOnlyMark.swift.
 */
object PickedOnlyMark {
    val TAG = listOf("nostr-vault", "picked-relays-only")

    /**
     * To add before signing. [relays]: what the post is for, null for an
     * ordinary one. None picked is still not everywhere.
     */
    fun tags(relays: List<String>?): List<List<String>> = if (relays == null) emptyList() else listOf(TAG)

    fun isOn(tags: List<List<String>>): Boolean = tags.any { it.take(TAG.size) == TAG }

    /** Un-delete posts to all your relays, and the mark doesn't say which were picked. */
    const val NO_UNDELETE =
        "Not posted. This post was only for the relays you picked, and un-delete sends to all your relays. The copy is kept here."
}
