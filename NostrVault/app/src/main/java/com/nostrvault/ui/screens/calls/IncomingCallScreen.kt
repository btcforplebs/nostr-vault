package com.nostrvault.ui.screens.calls

import android.Manifest
import android.content.pm.PackageManager
import android.widget.Toast
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.systemBarsPadding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Call
import androidx.compose.material.icons.filled.CallEnd
import androidx.compose.material.icons.filled.Videocam
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.service.calls.CallPermissions
import com.nostrvault.service.calls.CallState
import com.nostrvault.service.calls.CallType
import com.nostrvault.ui.components.AvatarImage

/**
 * A call coming in from someone you follow: who, voice or video, Decline / Accept (and Voice only on
 * a video call). Accept asks for the microphone (and camera) first; nothing is recorded or sent before.
 */
@Composable
fun IncomingCallScreen(state: CallState.Incoming, profile: FeedProfile?, onAccept: () -> Unit, onDecline: () -> Unit) {
    val context = LocalContext.current
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { granted ->
        if (granted[Manifest.permission.RECORD_AUDIO] == true || has(context, Manifest.permission.RECORD_AUDIO)) onAccept()
        else Toast.makeText(context, CallPermissions.NO_MIC, Toast.LENGTH_LONG).show()
    }
    val accept = {
        val need = CallPermissions.needed(state.type).filterNot { has(context, it) }
        if (need.isEmpty()) onAccept() else ask.launch(need.toTypedArray())
    }
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        modifier = Modifier.fillMaxSize().background(CallBackdrop).systemBarsPadding().padding(24.dp),
    ) {
        Spacer(Modifier.weight(1f))
        AvatarImage(url = profile?.pictureURL, pubkey = state.peer, size = 112.dp, displayName = profile?.bestName)
        Spacer(Modifier.height(16.dp))
        Text(profile?.bestName ?: state.peer.take(8) + "…", color = Color.White, fontSize = 26.sp, fontWeight = FontWeight.SemiBold)
        Text(if (state.type == CallType.VIDEO) "Incoming video call" else "Incoming voice call", color = Color.White.copy(alpha = 0.7f), fontSize = 16.sp)
        Spacer(Modifier.height(12.dp))
        Text(CallWords.DIRECT_CALL_NOTE, color = Color.White.copy(alpha = 0.55f), fontSize = 13.sp, textAlign = TextAlign.Center)
        Spacer(Modifier.weight(1f))
        Row(horizontalArrangement = Arrangement.SpaceEvenly, modifier = Modifier.fillMaxWidth().padding(bottom = 24.dp)) {
            CallRoundButton(Icons.Filled.CallEnd, "Decline", onDecline, color = CallRed, size = 72)
            CallRoundButton(
                if (state.type == CallType.VIDEO) Icons.Filled.Videocam else Icons.Filled.Call,
                "Accept", accept, color = CallGreen, size = 72,
            )
        }
    }
}

internal fun has(context: android.content.Context, permission: String) =
    ContextCompat.checkSelfPermission(context, permission) == PackageManager.PERMISSION_GRANTED
