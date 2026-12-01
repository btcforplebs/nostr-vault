package com.nostrvault.ui.screens.calls

import android.app.Activity
import android.os.Build
import android.view.WindowManager
import androidx.compose.foundation.layout.Box
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.service.calls.CallState

/**
 * Hosts the call views over the whole app (MainActivity): the incoming call, the call screen, or the
 * call bar when minimised. While a call rings or goes on, the window shows over the lock screen and
 * keeps the screen on.
 */
@Composable
fun CallOverlay(viewModel: CallViewModel = hiltViewModel()) {
    val state by viewModel.state.collectAsState()
    val minimised by CallOverlayState.minimised.collectAsState()
    val profiles by viewModel.profiles.collectAsState()
    val muted by viewModel.media.micMuted.collectAsState()
    LaunchedEffect(state) {
        CallOverlayState.observe(state)
        state.peer?.let(viewModel::ensureProfile)
    }
    WindowForCall(state)
    val profile = state.peer?.let { profiles[it] }
    when (CallWords.view(state, minimised)) {
        CallWords.View.NONE -> Unit
        CallWords.View.INCOMING -> (state as? CallState.Incoming)?.let {
            IncomingCallScreen(it, profile, onAccept = viewModel::accept, onDecline = viewModel::reject)
        }
        CallWords.View.SCREEN -> CallScreen(
            state, profile, viewModel.media,
            onHangup = viewModel::hangup,
            onMinimise = { CallOverlayState.minimised.value = true },
        )
        CallWords.View.BAR -> Box(Modifier) {
            CallBar(
                state, profile, muted,
                onOpen = { CallOverlayState.minimised.value = false },
                onHangup = viewModel::hangup,
                modifier = Modifier.align(Alignment.TopCenter),
            )
        }
    }
}

/** Over the lock screen and screen on while a call rings or goes on; back to normal when it ends. */
@Composable
private fun WindowForCall(state: CallState) {
    val activity = LocalContext.current as? Activity ?: return
    val ringing = state is CallState.Incoming
    val active = state.isActive
    DisposableEffect(ringing, active) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            activity.setShowWhenLocked(active)
            activity.setTurnScreenOn(ringing)
        }
        if (active) activity.window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        else activity.window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        onDispose {}
    }
}
