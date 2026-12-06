package com.nostrvault.ui.screens.groups

import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.service.groups.GroupUnread

/**
 * While [ref]'s chat is on screen and the app is in front, what arrives is
 * read (no dot, no alert); in the background it alerts like any other group.
 */
@Composable
fun GroupChatReading(ref: GroupRef, readState: GroupUnread) {
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(ref, lifecycle) {
        val observer = LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_RESUME -> readState.opened(ref)
                Lifecycle.Event.ON_PAUSE -> readState.closed(ref)
                else -> Unit
            }
        }
        lifecycle.addObserver(observer)
        onDispose {
            lifecycle.removeObserver(observer)
            readState.closed(ref)
        }
    }
}
