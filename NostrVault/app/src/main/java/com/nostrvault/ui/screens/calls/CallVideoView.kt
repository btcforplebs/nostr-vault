package com.nostrvault.ui.screens.calls

import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.viewinterop.AndroidView
import org.webrtc.EglBase
import org.webrtc.RendererCommon
import org.webrtc.SurfaceViewRenderer
import org.webrtc.VideoTrack

/** One WebRTC video track drawn into a SurfaceViewRenderer; the sink is taken off and the renderer released on leave. */
@Composable
fun CallVideoView(track: VideoTrack, egl: EglBase.Context, mirror: Boolean, overlay: Boolean, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val renderer = remember(track) {
        SurfaceViewRenderer(context).apply {
            init(egl, null)
            setMirror(mirror)
            setScalingType(RendererCommon.ScalingType.SCALE_ASPECT_FILL)
            setEnableHardwareScaler(true)
            setZOrderMediaOverlay(overlay)
        }
    }
    DisposableEffect(track, renderer) {
        runCatching { track.addSink(renderer) }
        onDispose {
            runCatching { track.removeSink(renderer) }
            runCatching { renderer.release() }
        }
    }
    AndroidView(factory = { renderer }, modifier = modifier)
}
