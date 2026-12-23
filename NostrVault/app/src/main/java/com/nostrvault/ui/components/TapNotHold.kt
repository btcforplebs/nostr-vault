package com.nostrvault.ui.components

import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.runtime.getValue
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics

/**
 * A tap for something inside a chat bubble. `clickable` would keep the long
 * press too, and the bubble's menu (react, reply, copy) could not be opened
 * from there; this takes only a short tap and leaves a hold to the bubble.
 */
internal fun Modifier.tapNotHold(onTap: () -> Unit): Modifier = composed {
    val current by rememberUpdatedState(onTap)
    semantics(mergeDescendants = true) {
        role = Role.Button
        onClick { current(); true }
    }.pointerInput(Unit) {
        awaitEachGesture {
            val down = awaitFirstDown()
            val up = waitForUpOrCancellation() ?: return@awaitEachGesture
            up.consume()
            if (up.uptimeMillis - down.uptimeMillis < viewConfiguration.longPressTimeoutMillis) current()
        }
    }
}
