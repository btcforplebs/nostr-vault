package com.nostrvault.ui.screens.dashboard

/**
 * When the relay half's seen-id set is cut back to the events it holds
 * (V-D16). It was cut whenever it passed [max]; with [max] events held
 * (allEvents keeps up to 10 000 plus slack) a cut left it above [max], so
 * every arriving event rebuilt a 10 000-id set and swept the whole set. Now
 * the next cut waits until a tenth of [max] more ids have come in.
 */
internal object SeenIdsPrune {
    /** The size past which the set is cut next, after a cut left [keptAfter] ids. */
    fun nextLimit(keptAfter: Int, max: Int): Int = maxOf(max, keptAfter + max / 10)
}
