package com.nostrvault.ui.screens.profile

/** How far reading someone's follow list got; NOT_FOUND: no relay asked gave one. */
enum class FollowingRead { LOADING, READ, NOT_FOUND }

/** What an empty Following tab says. */
internal fun followingEmptyLine(read: FollowingRead): String = when (read) {
    FollowingRead.LOADING -> "Loading…"
    FollowingRead.READ -> "Not following anyone yet"
    FollowingRead.NOT_FOUND -> "Couldn't find their follow list on the relays. Tap to try again."
}
