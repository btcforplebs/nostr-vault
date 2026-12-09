package com.nostrvault.ui.screens.profile

/**
 * The profile tab row keeps [PINNED] kinds as icon tabs and puts every other
 * kind on show behind a fourth "more" tab. The more tab takes the icon of the
 * kind picked from it, so the row still says which kind is open.
 */
internal object ProfileTabSlots {
    const val PINNED = 3

    data class Slots(
        /** The icon tabs, in order. */
        val tabs: List<ProfileSection>,
        /** The kinds in the more list, in order; empty when there is no more tab. */
        val more: List<ProfileSection>,
    )

    /**
     * Someone with songs gets Music in the row's last icon slot, in front of Replies (Logen 2026-12-06, RESEARCH
     * NV_PROFILE_MUSIC §4 A): Notes / Media / Music, then more. Without a Music tab the row is as before.
     * Web: profile-tabs.js splitTabRow. iOS: ProfileSection.barKinds.
     */
    fun of(visible: List<ProfileSection>): Slots {
        // Four kinds fit as four tabs; a more tab would only hide the fourth.
        if (visible.size <= PINNED + 1) return Slots(visible, emptyList())
        if (ProfileSection.MUSIC !in visible) return Slots(visible.take(PINNED), visible.drop(PINNED))
        val rest = visible - ProfileSection.MUSIC
        val tabs = rest.take(PINNED - 1) + ProfileSection.MUSIC
        return Slots(tabs, rest.drop(PINNED - 1))
    }

    /** The kind the more tab stands for: the open kind when it is in the list, else none. */
    fun moreSelection(slots: Slots, selected: ProfileSection): ProfileSection? =
        selected.takeIf { it in slots.more }
}
