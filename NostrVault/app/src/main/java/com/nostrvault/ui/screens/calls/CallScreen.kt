package com.nostrvault.ui.screens.calls

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBarsPadding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.VolumeUp
import androidx.compose.material.icons.filled.CallEnd
import androidx.compose.material.icons.filled.Cameraswitch
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.Mic
import androidx.compose.material.icons.filled.MicOff
import androidx.compose.material.icons.filled.Videocam
import androidx.compose.material.icons.filled.VideocamOff
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.service.calls.CallMedia
import com.nostrvault.service.calls.CallState
import com.nostrvault.service.calls.CallType
import com.nostrvault.service.calls.EndReason
import com.nostrvault.ui.components.AvatarImage
import kotlinx.coroutines.delay

/**
 * The call itself: calling, connecting, connected (with the clock) and the reason it ended, for two
 * seconds. Their video fills the screen and yours sits in a corner; a voice call shows their face.
 * Minimise keeps the call going under [CallBar].
 */
@Composable
fun CallScreen(state: CallState, profile: FeedProfile?, media: CallMedia, onHangup: () -> Unit, onMinimise: () -> Unit) {
    val remote by media.remoteVideo.collectAsState()
    val local by media.localVideo.collectAsState()
    val muted by media.micMuted.collectAsState()
    val speaker by media.speakerOn.collectAsState()
    val cameraOff by media.cameraOff.collectAsState()
    val connectedAt by CallOverlayState.connectedAt.collectAsState()
    var now by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(state is CallState.Connected) {
        while (state is CallState.Connected) { now = System.currentTimeMillis(); delay(1_000) }
    }
    val live = state !is CallState.Ended
    val failed = (state as? CallState.Ended)?.reason in setOf(EndReason.CONNECT_FAILED, EndReason.CONNECTION_LOST, EndReason.ERROR)
    val theirVideo = remote != null && live
    val name = profile?.bestName ?: (state.peer?.take(8)?.plus("…") ?: "")
    val status = CallWords.status(state, now, connectedAt?.takeIf { it.first == state.callId }?.second)

    Box(Modifier.fillMaxSize().background(CallBackdrop)) {
        remote?.takeIf { live }?.let { CallVideoView(it, media.eglContext, mirror = false, overlay = false, modifier = Modifier.fillMaxSize()) }
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            modifier = Modifier.fillMaxSize().systemBarsPadding().padding(24.dp),
        ) {
            if (theirVideo) {
                Text(name, color = Color.White, fontSize = 18.sp, fontWeight = FontWeight.SemiBold)
                Text(status, color = Color.White.copy(alpha = 0.8f), fontSize = 14.sp)
                Spacer(Modifier.weight(1f))
            } else {
                Spacer(Modifier.weight(1f))
                AvatarImage(url = profile?.pictureURL, pubkey = state.peer ?: "", size = 112.dp, displayName = profile?.bestName)
                Spacer(Modifier.height(16.dp))
                Text(name, color = Color.White, fontSize = 26.sp, fontWeight = FontWeight.SemiBold)
                Text(
                    status,
                    color = if (failed) CallRed else Color.White.copy(alpha = 0.75f),
                    fontSize = 16.sp,
                    textAlign = TextAlign.Center,
                )
                if (state is CallState.Offering) {
                    Spacer(Modifier.height(12.dp))
                    Text(CallWords.DIRECT_CALL_NOTE, color = Color.White.copy(alpha = 0.55f), fontSize = 13.sp, textAlign = TextAlign.Center)
                }
                Spacer(Modifier.weight(1f))
            }
            if (live) {
                Row(horizontalArrangement = Arrangement.SpaceEvenly, modifier = Modifier.fillMaxWidth()) {
                    CallRoundButton(if (muted) Icons.Filled.MicOff else Icons.Filled.Mic, if (muted) "Unmute" else "Mute", { media.setMicMuted(!muted) }, on = muted)
                    CallRoundButton(Icons.AutoMirrored.Filled.VolumeUp, "Speaker", { media.setSpeaker(!speaker) }, on = speaker)
                    if (state.type == CallType.VIDEO) {
                        CallRoundButton(if (cameraOff) Icons.Filled.VideocamOff else Icons.Filled.Videocam, if (cameraOff) "Camera on" else "Camera off", { media.setCameraOff(!cameraOff) }, on = cameraOff, enabled = local != null)
                        CallRoundButton(Icons.Filled.Cameraswitch, "Flip", { media.switchCamera() }, enabled = local != null && !cameraOff)
                    }
                    CallRoundButton(Icons.Filled.KeyboardArrowDown, "Minimise", onMinimise)
                }
                Spacer(Modifier.height(20.dp))
                CallRoundButton(Icons.Filled.CallEnd, "End", onHangup, color = CallRed, size = 72)
            }
        }
        if (live && !cameraOff) {
            local?.let {
                CallVideoView(
                    it, media.eglContext, mirror = true, overlay = true,
                    modifier = Modifier.align(Alignment.TopEnd).systemBarsPadding().padding(16.dp)
                        .size(width = 108.dp, height = 160.dp).clip(RoundedCornerShape(12.dp)),
                )
            }
        }
    }
}
