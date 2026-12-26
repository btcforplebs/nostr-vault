package com.nostrvault.service.groups

import android.content.Context
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.local.RelaysFeedPrefs
import com.nostrvault.data.local.RelaysFeedRelays
import com.nostrvault.data.model.FeedMode
import com.nostrvault.data.model.groups.RelayVisitedFeed
import com.nostrvault.service.FeedService
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.serialization.json.Json
import javax.inject.Inject
import javax.inject.Singleton

/**
 * "Open" on a relay's special feed: the Feed tab's Relays feed on that one
 * address. The Relays feed reads the relays you picked for it, and a post from
 * it goes only to those, so the pick itself changes, and yours is kept here to
 * go back to (RelayFeedVisitBar). Picking relays by hand ends the visit.
 * Apple twin: Services/Groups/RelayFeedVisit.swift.
 */
@Singleton
class RelayFeedVisit @Inject constructor(
    @ApplicationContext context: Context,
    private val configStore: ConfigStore,
    private val picks: RelaysFeedPrefs,
    private val feedService: FeedService,
) {
    private val prefs = context.getSharedPreferences(RelaysFeedPrefs.PREFS, Context.MODE_PRIVATE)
    private val visit = MutableStateFlow(
        prefs.getString(KEY, null)?.let { runCatching { Json.decodeFromString<RelayVisitedFeed>(it) }.getOrNull() },
    )

    /** The visit the Relays feed is on, if it still reads only that address. */
    val current: Flow<RelayVisitedFeed?> = combine(visit, configStore.activeAccountHexPubkey, picks.all) { v, account, all ->
        v?.takeIf { it.isOn(account, all[account]?.selected.orEmpty()) }
    }

    /** Shows the feed at [address] in the Relays feed. False when it can't be read there. */
    fun open(address: String, title: String): Boolean {
        val account = configStore.activeAccountHexPubkey.value
        val url = RelaysFeedRelays.normalize(address)
        if (account.isEmpty() || url == null) return false
        val entry = picks.entry(account)
        keep(RelayVisitedFeed.opening(url, title, account, entry.selected, visit.value))
        picks.save(account, entry.copy(selected = listOf(url)))
        if (feedService.feedMode.value != FeedMode.RELAYS) feedService.switchMode(FeedMode.RELAYS)
        return true
    }

    /** Back to the relays you had picked. */
    fun end() {
        val now = visit.value ?: return
        val account = configStore.activeAccountHexPubkey.value
        val entry = picks.entry(account)
        if (now.isOn(account, entry.selected)) picks.save(account, entry.copy(selected = now.before))
        keep(null)
    }

    private fun keep(next: RelayVisitedFeed?) {
        visit.value = next
        prefs.edit().putString(KEY, next?.let { Json.encodeToString(it) }).apply()
    }

    private companion object { const val KEY = "visit.v1" }
}
