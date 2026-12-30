package com.nostrvault.data.model.groups

/** Where Post goes in the Groups feed. With a relay open: to that relay alone, or nowhere. Never to your usual relays. */
sealed interface GroupsFeedPost {
    /** You have no group relay, so this is a feed like any other: a post as usual. */
    data object AsUsual : GroupsFeedPost

    /** The relay is on Never Connect, or your relays aren't known yet: no Post button. */
    data object Nowhere : GroupsFeedPost

    data class Only(val relay: String) : GroupsFeedPost

    companion object {
        fun from(page: GroupsFeedPage, isBlocked: (String) -> Boolean): GroupsFeedPost {
            val relay = page.relay?.url ?: return if (page.isKnown) AsUsual else Nowhere
            return if (isBlocked(relay)) Nowhere else Only(relay)
        }
    }
}
