package com.nostrvault.vaultguide

import com.nostrvault.tutorials.TutorialID
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * After "Your web of trust is built", the Feeds tutorial and the
 * notification question wait until Discover has drawn its first posts:
 * never a card or a system question over an empty feed that's still
 * loading (first-run report 2026-12-03 Android-8; web `main.jsx` holds its
 * tour the same way, `net/feed-shown.js`). iOS twin: FillYourVaultCoordinator.
 *
 * In memory only: if Discover never shows a post this launch, the next
 * launch starts the tutorial and asks as before.
 */
object FirstPostsGate {
    private val _waiting = MutableStateFlow(false)
    /** True from [hold] until Discover shows a post that wasn't on screen before. */
    val waiting: StateFlow<Boolean> = _waiting.asStateFlow()
    private var heldIds: Set<String> = emptySet()

    /** Opening Discover from the guide: [onScreen] are the note ids already drawn, which don't count. */
    fun hold(onScreen: Collection<String>) {
        heldIds = onScreen.toHashSet()
        _waiting.value = true
    }

    /** The feed drew [noteIds] in Discover or not. True once, when this ends the wait. */
    fun postsShown(inDiscover: Boolean, noteIds: List<String>): Boolean {
        if (!releases(_waiting.value, inDiscover, noteIds, heldIds)) return false
        _waiting.value = false
        heldIds = emptySet()
        return true
    }

    /** The wait ends on a Discover post that wasn't already on screen. */
    fun releases(waiting: Boolean, inDiscover: Boolean, noteIds: List<String>, heldIds: Set<String>): Boolean =
        waiting && inDiscover && noteIds.any { it !in heldIds }

    /**
     * The one notification question comes with nothing else up: not over
     * the locked guide, not while Discover is still empty, not over a
     * tutorial card (web asks once its tour is closed).
     */
    fun notificationMayAsk(
        guideLocked: Boolean,
        guidePhase: FillYourFeedPhase,
        waitingForPosts: Boolean,
        activeTutorial: TutorialID?,
    ): Boolean = !guideLocked && guidePhase == FillYourFeedPhase.OFF && !waitingForPosts && activeTutorial == null
}
