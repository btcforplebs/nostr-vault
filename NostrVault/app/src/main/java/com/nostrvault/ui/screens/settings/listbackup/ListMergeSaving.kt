package com.nostrvault.ui.screens.settings.listbackup

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.nostrvault.util.launchToTheEnd
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.isActive

/**
 * One save of a merged list. Kept by the page, not by the row with the button: the row goes away when it is
 * scrolled off, and the signer can take a while. A save that started always ends, and one that fails after the
 * page was left is said through [tellLater].
 */
internal class ListMergeSaving(private val tellLater: (String) -> Unit) {
    var busy by mutableStateOf(false)
        private set
    var problem by mutableStateOf("")
        private set

    /** [save] returns what to tell the person when it wasn't saved. */
    fun start(page: CoroutineScope, save: suspend () -> String?) {
        if (busy) return
        busy = true
        problem = ""
        page.launchToTheEnd {
            try {
                problem = save().orEmpty()
                if (problem.isNotEmpty() && !page.isActive) tellLater(problem)
            } finally {
                busy = false
            }
        }
    }

    fun clear() { problem = "" }
}
