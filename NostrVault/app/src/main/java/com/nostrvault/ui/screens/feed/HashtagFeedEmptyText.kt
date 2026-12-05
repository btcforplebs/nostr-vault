package com.nostrvault.ui.screens.feed

/**
 * The topic (#) feed's words when it has no posts. Under the "Unfiltered:
 * people you don't know yet" banner the list is everyone's, so it never
 * says "from people you follow or your network" there (NU5; first-run
 * report 2026-12-03). iOS twin: HashtagFeedEmptyText.swift.
 */
object HashtagFeedEmptyText {
    fun empty(selected: String?, everyone: Boolean, screened: Boolean): String = when {
        selected != null -> "No posts tagged #$selected yet"
        everyone || screened -> "No posts in your hashtags yet"
        else -> "No posts in your hashtags from people you follow or your network yet"
    }

    /** "The shield above shows everyone." only where the shield would change it. */
    fun pointsAtShield(everyone: Boolean, screened: Boolean): Boolean = !everyone && !screened
}
