package com.nostrvault.ui.components

/**
 * Whose account a message box was written on. The account active when the box stops being empty owns
 * what is in it until it is empty again, so a switch with the box still open can't send one
 * account's words or photos as another.
 */
object WrittenAs {
    const val NOT_SENT = "You switched accounts, so this wasn't sent. Switch back to the account you wrote it on to send it."

    /** The box's owner after an edit: [bound] while it holds something, [current] when it just started to. */
    fun next(bound: String, current: String, hasContent: Boolean): String = when {
        !hasContent -> ""
        bound.isNotEmpty() -> bound
        else -> current
    }

    /** Whether what [bound] wrote may go out while [current] is the active account. */
    fun mayGo(bound: String, current: String): Boolean = bound.isEmpty() || bound == current
}
