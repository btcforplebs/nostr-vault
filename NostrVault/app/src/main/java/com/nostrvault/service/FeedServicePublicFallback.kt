package com.nostrvault.service

/*
 * Following's public relays for follows with no relay list (Settings › Feed).
 * On by default (Logen 2026-12-11). Same text on iOS and web.
 */

/** The relays asked for follows with no relay list: the public three when turned on, else none. */
internal fun FeedService.publicFallbackRelays(): List<String> =
    if (configStore.config.value.followingPublicFallback) FeedOutboxPlan.PUBLIC_FALLBACK_RELAYS else emptyList()

/** The Settings › Feed switch. */
fun FeedService.setFollowingPublicFallback(on: Boolean) {
    configStore.update { it.copy(followingPublicFallback = on) }
    reconcileOutboxRelays()
}
