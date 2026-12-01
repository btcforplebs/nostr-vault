package com.nostrvault.ui.screens.calls

import android.widget.Toast
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Call
import androidx.compose.material.icons.filled.Videocam
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.service.calls.CallPermissions
import com.nostrvault.service.calls.CallType

/**
 * Voice and video Call buttons for a conversation's top bar (DM thread, and the right pane of the
 * two-pane inbox, which shows the same thread). Off for an account with no key on this device.
 * The microphone (and camera) are asked for on tap, never before.
 */
@Composable
fun DMCallActions(peer: String, enabled: Boolean, viewModel: CallViewModel = hiltViewModel()) {
    val context = LocalContext.current
    var pending by remember { mutableStateOf<CallType?>(null) }
    val onError: (String) -> Unit = { Toast.makeText(context, it, Toast.LENGTH_LONG).show() }
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        val type = pending ?: return@rememberLauncherForActivityResult
        pending = null
        if (CallPermissions.canCall { p -> has(context, p) }) viewModel.call(peer, type, onError) else onError(CallPermissions.NO_MIC)
    }
    val start: (CallType) -> Unit = { type ->
        val need = CallPermissions.needed(type).filterNot { has(context, it) }
        if (need.isEmpty()) viewModel.call(peer, type, onError) else { pending = type; ask.launch(need.toTypedArray()) }
    }
    IconButton(onClick = { start(CallType.VOICE) }, enabled = enabled) { Icon(Icons.Filled.Call, contentDescription = "Voice call") }
    IconButton(onClick = { start(CallType.VIDEO) }, enabled = enabled) { Icon(Icons.Filled.Videocam, contentDescription = "Video call") }
}
