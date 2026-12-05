package com.nostrvault.ui.screens.dashboard

/**
 * Work that only matters on screen (V-D10): asked while hidden, it waits and
 * runs once when the screen shows again, however many times it was asked.
 */
internal class OffScreenGate {
    private var onScreen = false
    private var pending = false

    /** Whether to run now; otherwise it is kept for [shown]. */
    @Synchronized fun request(): Boolean {
        if (onScreen) return true
        pending = true
        return false
    }

    /** The screen shows: true when work was asked for meanwhile. */
    @Synchronized fun shown(): Boolean {
        onScreen = true
        return pending.also { pending = false }
    }

    @Synchronized fun hidden() {
        onScreen = false
    }
}
