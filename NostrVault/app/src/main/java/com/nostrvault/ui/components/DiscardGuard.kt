package com.nostrvault.ui.components

import androidx.activity.compose.BackHandler
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.WindowBackground

/**
 * Asks "Discard?" before a form that can't be saved is closed with something in it; an untouched form closes at once.
 * Every way out goes through [leave]. Pure for the tests; [DiscardPrompt] shows the question.
 */
class DiscardGuard {
    /** Something is filled in or changed. */
    var changed by mutableStateOf(false)

    /** What to do once the person says Discard; not null while the question is up. */
    var asking by mutableStateOf<(() -> Unit)?>(null)
        private set

    /** Closes now when nothing would be lost, else asks first. */
    fun leave(close: () -> Unit) { if (changed) asking = close else close() }

    fun keepEditing() { asking = null }

    fun discard() {
        val close = asking ?: return
        asking = null
        changed = false
        close()
    }

    companion object {
        /** Whether any of a form's text fields holds more than spaces. */
        fun filledIn(vararg fields: String): Boolean = fields.any { it.isNotBlank() }
    }
}

@Composable
fun rememberDiscardGuard(): DiscardGuard = remember { DiscardGuard() }

/** The system's back button and gesture ask too, while [guard]'s form has something in it. */
@Composable
fun DiscardOnBack(guard: DiscardGuard, close: () -> Unit) {
    BackHandler(enabled = guard.changed) { guard.leave(close) }
}

/** "Discard this [noun]?" while [guard] is asking. Back or a tap outside keeps editing. */
@Composable
fun DiscardPrompt(guard: DiscardGuard, noun: String) {
    if (guard.asking == null) return
    AlertDialog(
        onDismissRequest = guard::keepEditing,
        title = { Text("Discard this $noun?") },
        text = { Text("What you added will be lost.") },
        confirmButton = { TextButton(onClick = guard::discard) { Text("Discard", color = ErrorRed) } },
        dismissButton = { TextButton(onClick = guard::keepEditing) { Text("Keep Editing") } },
        containerColor = WindowBackground,
    )
}
