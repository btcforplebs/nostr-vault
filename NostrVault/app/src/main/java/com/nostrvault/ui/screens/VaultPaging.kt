package com.nostrvault.ui.screens

/**
 * What a Vault list's end coming into sight does (V-D5, V-D7): show more of
 * what is held, page older events in from the relays, or nothing.
 *
 * [shown] is the list's display cap, [available] how many rows the list on
 * screen could show from what is held: after its filter (Mentions,
 * Zaps Only), not the whole held list. Comparing the cap with the unfiltered
 * count bumped the cap of a Mentions list again and again with nothing new to
 * show, and it never paged older. [noOlder]: the relays had nothing older.
 *
 * The screens re-ask after each page lands ([pageKey]), not only when the end
 * first comes into sight: a short list keeps its end in sight, so a check keyed
 * on that alone ran once and never again. Apple twin: V-A13.
 */
object VaultPaging {
    enum class Step { SHOW_MORE, PAGE_OLDER, NONE }

    fun step(shown: Int, available: Int, noOlder: Boolean, loading: Boolean): Step = when {
        available > shown -> Step.SHOW_MORE
        noOlder || loading -> Step.NONE
        else -> Step.PAGE_OLDER
    }
}
