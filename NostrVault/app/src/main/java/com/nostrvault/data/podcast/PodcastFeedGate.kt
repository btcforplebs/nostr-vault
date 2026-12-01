package com.nostrvault.data.podcast

import com.nostrvault.data.model.WebGate
import com.nostrvault.service.FeedService
import com.nostrvault.service.feedWhitelist
import com.nostrvault.service.myWeb

/**
 * The feed's gate for podcast discovery: the same web, hop past it,
 * whitelist and device accounts the feed judges notes by, plus the open
 * account's blocks. iOS reads `FeedService.feedGate`.
 */
internal fun FeedService.podcastGate(): PodcastGate {
    val whitelist = feedWhitelist()
    val own = deviceAccountHexes()
    return PodcastGate(
        web = WebGate.Web(
            own = if (whitelist.isEmpty()) own else own - whitelist,
            web = myWeb(),
            loose = _wotLoosePubkeys.value,
            whitelist = whitelist,
        ),
        blocked = blockedHexForActiveAccount().mapTo(HashSet()) { it.lowercase() },
    )
}
