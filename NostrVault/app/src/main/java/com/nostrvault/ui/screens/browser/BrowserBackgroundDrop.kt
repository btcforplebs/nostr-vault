package com.nostrvault.ui.screens.browser

/**
 * What the in-app browser does with its page when the app leaves the screen
 * and comes back (LogePhone freeze, 2026-12-05; Apple twin: InAppBrowserModel
 * dropForBackground / reopenAfterBackground, #3162).
 *
 * A page left open behind the app kept running its scripts and held its
 * renderer's memory (697 MB beside the app on LogePhone, 1.86 GB at that
 * day's jetsam). Off screen the page is swapped for a blank one, so the
 * renderer has nothing to run and the system can take it back; on return the
 * page opens again, fresh. A minimized page that plays ([WebAudioSession])
 * stays: its sound is the point.
 */
internal object BrowserBackgroundDrop {
    const val BLANK = "about:blank"

    /** The page to drop off screen, or null to leave it (closed, minimized, already dropped, nothing real loaded). */
    fun pageToDrop(url: String?, closed: Boolean, minimized: Boolean, alreadyDropped: Boolean): String? {
        if (closed || minimized || alreadyDropped) return null
        val page = url?.takeIf { it.isNotBlank() } ?: return null
        if (page.startsWith("about:") || page.startsWith("data:")) return null
        return page
    }

    sealed interface Reopen {
        /** The blank page sits right after the dropped one: step back to it, so history stays as it was. */
        data object GoBack : Reopen
        /** Anything else (history moved meanwhile): load the dropped page anew. */
        data class Load(val url: String) : Reopen
    }

    fun reopen(dropped: String, currentUrl: String?, backUrl: String?): Reopen =
        if (currentUrl == BLANK && backUrl == dropped) Reopen.GoBack else Reopen.Load(dropped)

    /** Forward never lands on the blank page a drop left behind. */
    fun canGoForwardTo(url: String?): Boolean = url != null && url != BLANK
}
