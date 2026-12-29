package com.nostrvault.data.model.groups

import kotlinx.serialization.Serializable

/**
 * A relay's special feed shown in the Relays feed, and the relays picked there
 * before it (RelayFeedVisit). Pure. Apple twin: Models/Groups/RelayVisitedFeed.swift.
 */
@Serializable
data class RelayVisitedFeed(
    val account: String,
    val url: String,
    /** "Popular · Trailhead". */
    val title: String,
    /** The relays you had picked. */
    val before: List<String>,
) {
    fun isOn(account: String, picked: List<String>): Boolean = this.account == account && picked == listOf(url)

    companion object {
        /** The visit after opening [url], given the one before it: going from feed to feed still leads back to your own relays. */
        fun opening(url: String, title: String, account: String, picked: List<String>, last: RelayVisitedFeed?): RelayVisitedFeed =
            RelayVisitedFeed(account, url, title, before = if (last?.isOn(account, picked) == true) last.before else picked)
    }
}
