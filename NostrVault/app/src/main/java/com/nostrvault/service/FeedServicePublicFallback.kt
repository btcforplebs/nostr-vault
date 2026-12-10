package com.nostrvault.service

import com.nostrvault.data.model.FeedMode
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.launch

/**
 * Follows with no relay list, and the user's choice to look for their notes
 * on the public relays (Settings › Feed, or the one-time Following card).
 * Off by default (Logen 2026-12-10). Same text on iOS and web.
 */
internal class FollowingPublicFallback {
    /** Follows asked about that came back with no usable relay list; null until counted. */
    val unlisted = MutableStateFlow<Int?>(null)

    @Volatile var countJob: Job? = null

    companion object {
        /**
         * How long after the last relay-list request the count waits: the
         * lists arrive over a few seconds, and every follow looks unlisted
         * before they do.
         */
        const val COUNT_AFTER_MS = 15_000L
    }
}

/** The relays asked for follows with no relay list: the public three when turned on, else none. */
internal fun FeedService.publicFallbackRelays(): List<String> =
    if (configStore.config.value.followingPublicFallback) FeedOutboxPlan.PUBLIC_FALLBACK_RELAYS else emptyList()

/** Follows with no relay list, once counted (null before). */
val FeedService.followsWithoutRelayList: StateFlow<Int?> get() = publicFallback.unlisted.asStateFlow()

/**
 * The one-time card's count: how many follows have no relay list, while the
 * card is still unanswered and the public relays are off; null hides it.
 */
fun FeedService.publicFallbackCardCount(): Flow<Int?> =
    combine(configStore.config, publicFallback.unlisted, feedMode) { config, unlisted, mode ->
        unlisted?.takeIf {
            it > 0 && mode == FeedMode.FOLLOWING &&
                !config.followingPublicFallbackAsked && !config.followingPublicFallback
        }
    }.distinctUntilChanged()

/** The card's Yes (turns the public relays on) or Not now. Either way it is answered for good. */
fun FeedService.answerPublicFallbackCard(yes: Boolean) {
    configStore.update { it.copy(followingPublicFallbackAsked = true, followingPublicFallback = it.followingPublicFallback || yes) }
    if (yes) reconcileOutboxRelays()
}

/** The Settings › Feed switch. Also counts as the card's answer. */
fun FeedService.setFollowingPublicFallback(on: Boolean) {
    configStore.update { it.copy(followingPublicFallback = on, followingPublicFallbackAsked = true) }
    reconcileOutboxRelays()
}

/**
 * Counts the follows with no relay list [FollowingPublicFallback.COUNT_AFTER_MS]
 * after the latest relay-list request for them. Only follows whose list was
 * asked for count: one never asked is unknown, not unlisted.
 */
internal fun FeedService.scheduleUnlistedCount(follows: List<String>) {
    publicFallback.countJob?.cancel()
    publicFallback.countJob = scope.launch {
        delay(FollowingPublicFallback.COUNT_AFTER_MS)
        val now = System.currentTimeMillis() / 1000
        val checks = nostrService.relayListChecks
        val asked = follows.filter { !checks.isStale(it, now) }
        publicFallback.unlisted.value = FeedOutboxPlan.unlisted(asked, nostrService.outboxRelays.value).size
    }
}
